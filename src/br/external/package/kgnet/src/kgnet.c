/*
 * kgnet: a SOCKS5 server whose connections are the TCP links of the ESP8266 of the Karabas board (Ф7).
 *
 * The module keeps its stock AT firmware (1.7.x): kgnet talks AT on its UART (ttyLXU1), up to 5 links at once
 * (AT+CIPMUX=1), each in passive receive mode (AT+CIPRECVMODE=1: the module keeps up to 2920 bytes per link and
 * closes its TCP window until they are read with AT+CIPRECVDATA, so every link has its own flow control).
 * hev-socks5-tunnel turns tun0 into SOCKS5 connections to kgnet; with its mapped DNS the names come here as
 * names and go to AT+CIPSTART as they are (the module resolves them). TCP only, no incoming connections.
 *
 * At the start: find the speed of the module (115200 or the work speed), AT+RST (its stored settings back),
 * wait for its Wi-Fi, ATE0, CIPMUX=1, CIPRECVMODE=1, AT+UART_CUR=<speed>,8,1,0,2 (CTS of the core; not stored
 * in the module). At SIGTERM / SIGINT: AT+RST (115200 again for the other cores and the next start).
 *
 *   kgnet [-d /dev/ttyLXU1] [-b 921600] [-p 1080] [-v]
 *
 * Copyright (C) 2026 Karabas Go Linux core authors. GPL-3.0-or-later.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <arpa/inet.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#define NLINK 5
#define CHUNK 2048                      /* CIPSEND / CIPRECVDATA at most */

static const char *dev = "/dev/ttyLXU1";
static int work_baud = 921600, port = 1080, verbose = 0;
static int ufd = -1, lfd = -1;
static volatile sig_atomic_t quit = 0;

static void logf_(int lvl, const char *fmt, ...)
{
	if (lvl > verbose) return;
	va_list ap; va_start(ap, fmt);
	fprintf(stderr, "kgnet: "); vfprintf(stderr, fmt, ap); fputc('\n', stderr);
	va_end(ap);
}
#define LOG(...) logf_(0, __VA_ARGS__)
#define DBG(...) logf_(1, __VA_ARGS__)
#define DBG2(...) logf_(2, __VA_ARGS__)

static long long now_ms(void)
{
	struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

/* ------------------------------------------------------------------ the UART */

static speed_t speed_of(int b)
{
	switch (b) {
	case 115200: return B115200; case 230400: return B230400; case 460800: return B460800;
	case 921600: return B921600; case 1000000: return B1000000; case 1500000: return B1500000;
	default: return 0;
	}
}

static int uart_speed(int b)
{
	struct termios t;
	if (tcgetattr(ufd, &t)) return -1;
	cfmakeraw(&t);
	t.c_cflag |= CLOCAL | CREAD; t.c_cflag &= ~CRTSCTS;
	t.c_cc[VMIN] = 0; t.c_cc[VTIME] = 0;
	cfsetispeed(&t, speed_of(b)); cfsetospeed(&t, speed_of(b));
	if (tcsetattr(ufd, TCSANOW, &t)) return -1;
	tcflush(ufd, TCIOFLUSH);
	return 0;
}

static int uart_write(const void *p, int n)
{
	const uint8_t *b = p;
	while (n > 0) {
		int w = write(ufd, b, n);
		if (w < 0) {
			if (errno == EINTR) continue;
			if (errno == EAGAIN) { struct pollfd pf = { ufd, POLLOUT, 0 }; poll(&pf, 1, 100); continue; }
			return -1;
		}
		b += w; n -= w;
	}
	return 0;
}

static int uart_cmd(const char *fmt, ...)
{
	char buf[300]; va_list ap; va_start(ap, fmt);
	int n = vsnprintf(buf, sizeof(buf) - 2, fmt, ap); va_end(ap);
	DBG2("-> %s", buf);
	buf[n++] = '\r'; buf[n++] = '\n';
	return uart_write(buf, n);
}

/* ------------------------------------------------------------------ the AT receive parser */

static char line[512]; static int line_n = 0;
static int raw_left = 0, raw_link = -1;          /* inside +CIPRECVDATA,<n>: */
static int prompt = 0;                           /* "> " of CIPSEND seen */

struct link {
	int fd;                                       /* the SOCKS client, -1 = free */
	int hs;                                       /* 0 greeting, 1 request, 2 connecting, 3 open */
	uint8_t hsb[300]; int hsn;
	char host[256]; int dport;
	int avail;                                    /* bytes the module holds for this link (+IPD) */
	int esp_closed;                               /* the module said <id>,CLOSED */
	int cl_eof;                                   /* the client closed its side */
	int close_sent;
	uint8_t out[CHUNK]; int out_n, out_off;       /* module -> client, not written yet */
	uint8_t pend[300]; int pend_n;                /* client bytes that came with the request */
	long long t_start;
};
static struct link L[NLINK];

/* the command in flight: what ends it */
enum { C_NONE, C_GEN, C_START, C_SEND, C_RECV, C_CLOSE, C_LEN };
static int cmd = C_NONE, cmd_link = -1, cmd_ok = 0, cmd_done = 0;
static long long cmd_t0;
static uint8_t sendbuf[CHUNK]; static int send_n = 0, send_written = 0;
static int recv_got = 0;

static void link_free(int i);

static void on_line(const char *s)
{
	int id, n;
	if (!*s) return;
	DBG2("<- %s", s);
	if (sscanf(s, "+IPD,%d,%d", &id, &n) == 2 && id >= 0 && id < NLINK) {
		L[id].avail = n;
		return;
	}
	if (sscanf(s, "%d,CLOSED", &id) == 1 && id >= 0 && id < NLINK && strstr(s, ",CLOSED")) {
		L[id].esp_closed = 1;
		DBG("link %d closed by the module", id);
		if (cmd == C_START && cmd_link == id) { cmd_done = 1; cmd_ok = 0; }
		return;
	}
	if (sscanf(s, "%d,CONNECT", &id) == 1 && strstr(s, ",CONNECT")) return;
	if (!strncmp(s, "+CIPRECVLEN:", 12)) {
		/* the bytes the module holds per link: the check of the +IPD counts */
		const char *p = s + 12;
		for (int i = 0; i < NLINK && *p; i++) {
			int v = atoi(p);
			if (L[i].fd >= 0 && L[i].hs == 3 && v > L[i].avail) {
				DBG("link %d: %d bytes waiting, +IPD said %d", i, v, L[i].avail);
				L[i].avail = v;
			}
			p = strchr(p, ','); if (!p) break; p++;
		}
		return;
	}
	if (!strncmp(s, "WIFI ", 5) || !strcmp(s, "ready") || !strncmp(s, "busy ", 5) ||
	    !strncmp(s, "Recv ", 5) || !strncmp(s, "+CIPRECVDATA", 12)) {
		if (!strncmp(s, "WIFI ", 5) || !strcmp(s, "ready")) LOG("module: %s", s);
		return;
	}
	if (cmd == C_NONE) return;
	if (!strcmp(s, "OK")) {
		if (cmd == C_SEND) return;                /* SEND OK ends it */
		cmd_done = 1; cmd_ok = 1;
	} else if (!strcmp(s, "SEND OK")) {
		cmd_done = 1; cmd_ok = 1;
	} else if (!strcmp(s, "ERROR") || !strcmp(s, "SEND FAIL") || !strcmp(s, "FAIL") ||
		   !strcmp(s, "ALREADY CONNECTED") || !strcmp(s, "link is not valid") ||
		   !strcmp(s, "DNS Fail")) {
		if (!strcmp(s, "ALREADY CONNECTED")) return;  /* OK / ERROR follows */
		cmd_done = 1; cmd_ok = 0;
	}
}

static void uart_input(const uint8_t *b, int n)
{
	for (int i = 0; i < n; i++) {
		uint8_t c = b[i];
		if (raw_left) {
			struct link *l = &L[raw_link];
			if (l->out_n < CHUNK) l->out[l->out_n++] = c;
			recv_got++;
			if (--raw_left == 0) DBG2("<- %d bytes for link %d", recv_got, raw_link);
			continue;
		}
		if (c == '\n') {
			while (line_n && line[line_n - 1] == '\r') line_n--;
			line[line_n] = 0; on_line(line); line_n = 0;
			continue;
		}
		if (line_n < (int)sizeof(line) - 1) line[line_n++] = c;
		if (c == ' ' && line_n == 2 && line[0] == '>') { prompt = 1; line_n = 0; continue; }
		if (c == ':' && cmd == C_RECV && line_n > 13 && !strncmp(line, "+CIPRECVDATA,", 13)) {
			line[line_n - 1] = 0;
			raw_left = atoi(line + 13); raw_link = cmd_link; line_n = 0;
			if (raw_left <= 0 || raw_left > CHUNK) raw_left = 0;
			/* here, in the order of the stream: a +IPD after this line counts the bytes left after it */
			L[raw_link].avail -= raw_left;
			if (L[raw_link].avail < 0) L[raw_link].avail = 0;
		}
	}
}

static void uart_poll(int ms)
{
	struct pollfd pf = { ufd, POLLIN, 0 };
	if (poll(&pf, 1, ms) > 0 && (pf.revents & POLLIN)) {
		uint8_t b[4096]; int n = read(ufd, b, sizeof(b));
		if (n > 0) uart_input(b, n);
	}
}

/* a command at the start (nothing else in flight): wait for its end */
static int at_sync(int ms, const char *fmt, ...)
{
	char buf[300]; va_list ap; va_start(ap, fmt); vsnprintf(buf, sizeof(buf), fmt, ap); va_end(ap);
	cmd = C_GEN; cmd_done = 0; cmd_ok = 0;
	uart_cmd("%s", buf);
	long long t = now_ms();
	while (!cmd_done && now_ms() - t < ms && !quit) uart_poll(50);
	cmd = C_NONE;
	return cmd_done && cmd_ok;
}

static int wait_line(const char *what, int ms)
{
	/* a line (ready, WIFI GOT IP) after a reset: watch the raw lines */
	long long t = now_ms();
	while (now_ms() - t < ms && !quit) {
		struct pollfd pf = { ufd, POLLIN, 0 };
		if (poll(&pf, 1, 50) > 0) {
			uint8_t b[512]; int n = read(ufd, b, sizeof(b));
			for (int i = 0; i < n; i++) {
				if (b[i] == '\n') {
					while (line_n && line[line_n - 1] == '\r') line_n--;
					line[line_n] = 0;
					if (line_n) DBG2("<- %s", line);
					int hit = strstr(line, what) != NULL;
					line_n = 0;
					if (hit) return 1;
				} else if (line_n < (int)sizeof(line) - 1 && b[i] >= 0x20 && b[i] < 0x7f) line[line_n++] = b[i];
			}
		}
	}
	return 0;
}

/* ------------------------------------------------------------------ the module up */

static int esp_find(void)
{
	int bauds[2] = { 115200, work_baud };
	for (int k = 0; k < 3; k++)
		for (int j = 0; j < 2; j++) {
			uart_speed(bauds[j]); usleep(20000);
			uart_write("\r\n", 2); usleep(50000); tcflush(ufd, TCIFLUSH); line_n = 0;
			if (at_sync(500, "AT")) { DBG("module answers at %d", bauds[j]); return bauds[j]; }
		}
	return 0;
}

static int esp_up(void)
{
	int b = esp_find();
	if (!b) { LOG("no answer from the module on %s", dev); return -1; }
	at_sync(1000, "AT+RST");
	uart_speed(115200);                            /* after the reset: the stored speed */
	if (!wait_line("ready", 5000)) LOG("no ready after AT+RST");
	if (!at_sync(1000, "AT") && esp_find() != 115200) { LOG("the module is lost after AT+RST"); return -1; }
	at_sync(1000, "ATE0");
	/* its Wi-Fi: the network the board firmware set up (Setup Wi-Fi), auto connect */
	long long t = now_ms(); int ip = 0;
	while (now_ms() - t < 20000 && !quit) {
		cmd = C_GEN; cmd_done = 0; cmd_ok = 0;
		uart_cmd("AT+CIPSTATUS");
		long long t1 = now_ms(); int st = 0;
		while (!cmd_done && now_ms() - t1 < 2000) {
			struct pollfd pf = { ufd, POLLIN, 0 };
			if (poll(&pf, 1, 50) > 0) {
				uint8_t bb[512]; int n = read(ufd, bb, sizeof(bb));
				for (int i = 0; i < n; i++) {
					if (bb[i] == '\n') {
						while (line_n && line[line_n - 1] == '\r') line_n--;
						line[line_n] = 0;
						if (!strncmp(line, "STATUS:", 7)) st = atoi(line + 7);
						on_line(line); line_n = 0;
					} else if (line_n < (int)sizeof(line) - 1) line[line_n++] = bb[i];
				}
			}
		}
		cmd = C_NONE;
		if (st >= 2 && st <= 4) { ip = 1; break; }
		sleep(1);
	}
	if (!ip) LOG("the module has no Wi-Fi yet (set it up in the boot menu: Setup Wi-Fi); going on");
	if (!at_sync(1000, "AT+CIPMUX=1") || !at_sync(1000, "AT+CIPRECVMODE=1")) {
		LOG("CIPMUX / CIPRECVMODE failed"); return -1;
	}
	if (work_baud != 115200) {
		if (!at_sync(1000, "AT+UART_CUR=%d,8,1,0,2", work_baud)) { LOG("AT+UART_CUR failed"); return -1; }
		usleep(50000);
		uart_speed(work_baud);
		if (!at_sync(1000, "AT") && !at_sync(1000, "AT")) {
			LOG("no answer at %d", work_baud); return -1;
		}
	}
	LOG("module up at %d baud, %s", work_baud, ip ? "Wi-Fi connected" : "no Wi-Fi");
	return 0;
}

static void esp_down(void)
{
	if (ufd < 0) return;
	at_sync(1000, "AT+RST");
	usleep(200000);
}

/* ------------------------------------------------------------------ SOCKS5 */

static void link_free(int i)
{
	struct link *l = &L[i];
	if (l->fd >= 0) close(l->fd);
	memset(l, 0, sizeof(*l));
	l->fd = -1;
}

static void socks_reply(struct link *l, int rep)
{
	uint8_t r[10] = { 5, rep, 0, 1, 0, 0, 0, 0, 0, 0 };
	if (write(l->fd, r, 10) != 10) { /* the client goes away: its close comes later */ }
}

/* the handshake bytes of a client: 1 = go on, 0 = wait for more, -1 = drop */
static int socks_hs(int i)
{
	struct link *l = &L[i];
	uint8_t *b = l->hsb;
	if (l->hs == 0) {
		if (l->hsn < 2) return 0;
		if (b[0] != 5) return -1;
		int need = 2 + b[1];
		if (l->hsn < need) return 0;
		uint8_t r[2] = { 5, 0 };
		if (!memchr(b + 2, 0, b[1])) { r[1] = 0xff; if (write(l->fd, r, 2) < 0) {} return -1; }
		if (write(l->fd, r, 2) != 2) return -1;
		memmove(b, b + need, l->hsn - need); l->hsn -= need; l->hs = 1;
	}
	if (l->hs == 1) {
		if (l->hsn < 5) return 0;
		int need;
		if (b[3] == 1) need = 10;
		else if (b[3] == 3) need = 7 + b[4];
		else { socks_reply(l, 8); return -1; }  /* IPv6: no */
		if (l->hsn < need) return 0;
		if (b[1] != 1) { socks_reply(l, 7); return -1; }   /* CONNECT only */
		if (b[3] == 1) snprintf(l->host, sizeof(l->host), "%u.%u.%u.%u", b[4], b[5], b[6], b[7]);
		else { memcpy(l->host, b + 5, b[4]); l->host[b[4]] = 0; }
		l->dport = b[need - 2] << 8 | b[need - 1];
		for (char *p = l->host; *p; p++) if (*p == '"' || *p == '\\' || *p < 0x20) { socks_reply(l, 1); return -1; }
		l->pend_n = l->hsn - need;
		memcpy(l->pend, b + need, l->pend_n);
		l->hs = 2;
		DBG("link %d: connect %s:%d", i, l->host, l->dport);
	}
	return 1;
}

/* ------------------------------------------------------------------ the scheduler: one AT command at a time */

static int rr = 0;
static long long last_len = 0;

static void cmd_begin(int c, int i)
{
	cmd = c; cmd_link = i; cmd_done = 0; cmd_ok = 0; cmd_t0 = now_ms();
	prompt = 0; recv_got = 0;
}

static void schedule(void)
{
	if (cmd != C_NONE) return;
	int any = 0;
	for (int k = 0; k < NLINK; k++) {
		int i = (rr + k) % NLINK;
		struct link *l = &L[i];
		if (l->fd < 0) continue;
		if (l->hs == 2 && !l->t_start) {
			cmd_begin(C_START, i); l->t_start = now_ms();
			uart_cmd("AT+CIPSTART=%d,\"TCP\",\"%s\",%d", i, l->host, l->dport);
			rr = i + 1; return;
		}
		if (l->hs != 3) continue;
		any = 1;
		/* module -> client: room for a chunk */
		if (l->avail > 0 && l->out_n == 0) {
			int n = l->avail < CHUNK ? l->avail : CHUNK;
			cmd_begin(C_RECV, i);
			uart_cmd("AT+CIPRECVDATA=%d,%d", i, n);
			rr = i + 1; return;
		}
		/* client -> module */
		if (!l->esp_closed && !l->close_sent) {
			int n = 0;
			if (l->pend_n) { memcpy(sendbuf, l->pend, l->pend_n); n = l->pend_n; l->pend_n = 0; }
			else if (!l->cl_eof) {
				n = recv(l->fd, sendbuf, CHUNK, MSG_DONTWAIT);
				if (n == 0) { l->cl_eof = 1; DBG("link %d: client eof", i); }
				else if (n < 0) { if (errno != EAGAIN && errno != EWOULDBLOCK) l->cl_eof = 1; n = 0; }
			}
			if (n > 0) {
				send_n = n; send_written = 0;
				cmd_begin(C_SEND, i);
				uart_cmd("AT+CIPSEND=%d,%d", i, n);
				rr = i + 1; return;
			}
			if (l->cl_eof) {
				cmd_begin(C_CLOSE, i); l->close_sent = 1;
				uart_cmd("AT+CIPCLOSE=%d", i);
				rr = i + 1; return;
			}
		}
	}
	/* nothing to do with open links: once a second ask the module what it holds (a lost +IPD stalls a link:
	   the module, its buffer full, has nothing new to tell) */
	if (any && now_ms() - last_len > 1000) {
		last_len = now_ms();
		cmd_begin(C_LEN, 0);
		uart_cmd("AT+CIPRECVLEN?");
	}
}

static void cmd_progress(void)
{
	if (cmd == C_SEND && prompt && !send_written) {
		uart_write(sendbuf, send_n); send_written = 1;
		DBG2("-> %d bytes for link %d", send_n, cmd_link);
	}
	if (cmd != C_NONE && !cmd_done && now_ms() - cmd_t0 > (cmd == C_START ? 20000 : 5000)) {
		LOG("command timeout (kind %d, link %d)", cmd, cmd_link);
		cmd_done = 1; cmd_ok = 0;
		if (cmd == C_SEND && !send_written) uart_write("\r\n", 2);
	}
	if (cmd == C_NONE || !cmd_done || raw_left) return;
	struct link *l = &L[cmd_link];
	switch (cmd) {
	case C_START:
		if (l->fd >= 0) {
			if (cmd_ok && !l->esp_closed) { l->hs = 3; socks_reply(l, 0); DBG("link %d open", cmd_link); }
			else { LOG("connect %s:%d failed", l->host, l->dport); socks_reply(l, 5); l->esp_closed = 1; l->hs = 3; l->cl_eof = 1; }
		} else if (cmd_ok) uart_cmd("AT+CIPCLOSE=%d", cmd_link);   /* the client went away meanwhile */
		break;
	case C_RECV:
		if (!cmd_ok || recv_got == 0) l->avail = 0;
		break;
	case C_LEN:
		break;
	case C_SEND:
		if (!cmd_ok) { LOG("link %d: send failed", cmd_link); l->cl_eof = 1; }
		break;
	case C_CLOSE:
		break;
	}
	cmd = C_NONE;
}

/* ------------------------------------------------------------------ main */

static void on_sig(int s) { (void)s; quit = 1; }

int main(int argc, char **argv)
{
	int o;
	while ((o = getopt(argc, argv, "d:b:p:v")) != -1)
		switch (o) {
		case 'd': dev = optarg; break;
		case 'b': work_baud = atoi(optarg); break;
		case 'p': port = atoi(optarg); break;
		case 'v': verbose++; break;
		default:
			fprintf(stderr, "kgnet [-d /dev/ttyLXU1] [-b 921600] [-p 1080] [-v]\n"); return 2;
		}
	if (!speed_of(work_baud)) { fprintf(stderr, "kgnet: speed %d not supported\n", work_baud); return 2; }
	signal(SIGTERM, on_sig); signal(SIGINT, on_sig); signal(SIGPIPE, SIG_IGN);
	for (int i = 0; i < NLINK; i++) { memset(&L[i], 0, sizeof(L[i])); L[i].fd = -1; }

	ufd = open(dev, O_RDWR | O_NOCTTY);
	if (ufd < 0) { perror(dev); return 1; }
	if (esp_up()) { close(ufd); return 1; }

	lfd = socket(AF_INET, SOCK_STREAM, 0);
	int one = 1; setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
	struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
	if (bind(lfd, (struct sockaddr *)&a, sizeof(a)) || listen(lfd, 8)) { perror("socks listen"); esp_down(); return 1; }
	LOG("SOCKS5 on 127.0.0.1:%d", port);

	while (!quit) {
		struct pollfd pf[2 + NLINK]; int np = 0, idx[NLINK];
		pf[np++] = (struct pollfd){ ufd, POLLIN, 0 };
		int free_slot = -1;
		for (int i = 0; i < NLINK; i++) if (L[i].fd < 0) { free_slot = i; break; }
		pf[np++] = (struct pollfd){ lfd, free_slot >= 0 ? POLLIN : 0, 0 };
		for (int i = 0; i < NLINK; i++) {
			idx[i] = -1;
			struct link *l = &L[i];
			if (l->fd < 0) continue;
			short ev = 0;
			if (l->hs < 2) ev |= POLLIN;
			if (l->hs == 3 && !l->cl_eof && !l->esp_closed && cmd == C_NONE) ev |= POLLIN;
			if (l->out_n) ev |= POLLOUT;
			idx[i] = np; pf[np++] = (struct pollfd){ l->fd, ev, 0 };
		}
		int busy = cmd != C_NONE;
		poll(pf, np, busy ? 20 : 200);

		if (pf[0].revents & POLLIN) {
			uint8_t b[4096]; int n = read(ufd, b, sizeof(b));
			if (n > 0) uart_input(b, n);
		}
		if (pf[1].revents & POLLIN) {
			int c = accept(lfd, NULL, NULL);
			if (c >= 0) {
				int s = free_slot;
				fcntl(c, F_SETFL, O_NONBLOCK);
				setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
				memset(&L[s], 0, sizeof(L[s])); L[s].fd = c;
				DBG("client in slot %d", s);
			}
		}
		for (int i = 0; i < NLINK; i++) {
			struct link *l = &L[i];
			if (l->fd < 0 || idx[i] < 0) continue;
			short re = pf[idx[i]].revents;
			if (l->hs < 2 && (re & (POLLIN | POLLHUP | POLLERR))) {
				int n = recv(l->fd, l->hsb + l->hsn, sizeof(l->hsb) - l->hsn, MSG_DONTWAIT);
				if (n <= 0) { link_free(i); continue; }
				l->hsn += n;
				if (socks_hs(i) < 0) { link_free(i); continue; }
			}
			if (l->out_n && (re & POLLOUT)) {
				int w = send(l->fd, l->out + l->out_off, l->out_n - l->out_off, MSG_DONTWAIT | MSG_NOSIGNAL);
				if (w > 0) { l->out_off += w; if (l->out_off == l->out_n) l->out_n = l->out_off = 0; }
				else if (w < 0 && errno != EAGAIN) { l->out_n = l->out_off = 0; l->cl_eof = 1; }
			}
			if (re & POLLERR) l->cl_eof = 1;
		}
		cmd_progress();
		/* done links: the module closed and everything handed over, or the client gone and the link closed */
		for (int i = 0; i < NLINK; i++) {
			struct link *l = &L[i];
			if (l->fd < 0 || l->hs != 3 || (cmd != C_NONE && cmd_link == i)) continue;
			if (l->esp_closed && !l->avail && !l->out_n) {
				if (!l->cl_eof) shutdown(l->fd, SHUT_WR);
				DBG("link %d done", i);
				link_free(i);
			} else if (l->cl_eof && l->close_sent && !l->out_n) {
				l->esp_closed = 1; l->avail = 0;      /* CIPCLOSE answered: the link is free */
			}
		}
		schedule();
		cmd_progress();
	}
	LOG("stopping");
	for (int i = 0; i < NLINK; i++) if (L[i].fd >= 0) link_free(i);
	esp_down();
	return 0;
}
