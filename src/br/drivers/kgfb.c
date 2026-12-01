// SPDX-License-Identifier: GPL-2.0
/*
 * kgfb: the screen of the Karabas Linux core (karabas-go-core-linux, Ф8: src/rtl/lx_video.v + lx_sram.v).
 *
 * The frame is in the SRAM of the board: 1024 lines of 640 bytes, one byte a pixel (an index of a palette of 256
 * colours: PSEUDOCOLOR), shown 640x480 at 60 Hz. The screen starts at frame line YOFF and wraps past line 1023,
 * so fbcon scrolls by moving YOFF (ywrap) and draws one new text line instead of moving the whole screen.
 *
 * reg 0: the frame (memory, 0x50000000); reg 1: the registers (0xf0006000):
 *   0x000 CTRL  bit 0: show the frame (black after a reset of the CPU)
 *   0x004 YOFF  the frame line of screen row 0 (0..1023)
 *   0x400 + 4n  colour n, 0x00RRGGBB (write only)
 */
#include <linux/fb.h>
#include <linux/io.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>

#define KGFB_W		640
#define KGFB_H		480
#define KGFB_VH		1024		/* frame lines (the YOFF wrap) */
#define KGFB_CTRL	0x000
#define KGFB_YOFF	0x004
#define KGFB_PAL	0x400

struct kgfb {
	void __iomem *regs;
	u32 pseudo_palette[16];
};

static int kgfb_check_var(struct fb_var_screeninfo *var, struct fb_info *info)
{
	/* one mode only */
	if (var->xres > KGFB_W || var->yres > KGFB_H || var->bits_per_pixel > 8)
		return -EINVAL;
	var->xres = var->xres_virtual = KGFB_W;
	var->yres = KGFB_H;
	var->yres_virtual = KGFB_VH;
	var->bits_per_pixel = 8;
	var->red = var->green = var->blue = info->var.red;
	var->transp = info->var.transp;
	var->grayscale = 0;
	var->nonstd = 0;
	var->xoffset = 0;
	if (var->yoffset >= KGFB_VH)
		var->yoffset = 0;
	return 0;
}

static int kgfb_setcolreg(unsigned int regno, unsigned int red, unsigned int green, unsigned int blue,
			  unsigned int transp, struct fb_info *info)
{
	struct kgfb *kg = info->par;

	if (regno >= 256)
		return -EINVAL;
	writel(((red >> 8) << 16) | ((green >> 8) << 8) | (blue >> 8), kg->regs + KGFB_PAL + 4 * regno);
	return 0;
}

static int kgfb_pan_display(struct fb_var_screeninfo *var, struct fb_info *info)
{
	struct kgfb *kg = info->par;

	/* the hardware always wraps: ywrap and ypan are the same here */
	if (var->xoffset || var->yoffset >= KGFB_VH)
		return -EINVAL;
	writel(var->yoffset, kg->regs + KGFB_YOFF);
	return 0;
}

static int kgfb_blank(int blank, struct fb_info *info)
{
	struct kgfb *kg = info->par;

	writel(blank == FB_BLANK_UNBLANK ? 1 : 0, kg->regs + KGFB_CTRL);
	return 0;
}

/* 4 pixels of a glyph (bits 3..0 = left to right) -> the bytes of a word (little endian: the left pixel low) */
static const u32 kgfb_tab[16] = {
	0x00000000, 0xff000000, 0x00ff0000, 0xffff0000, 0x0000ff00, 0xff00ff00, 0x00ffff00, 0xffffff00,
	0x000000ff, 0xff0000ff, 0x00ff00ff, 0xffff00ff, 0x0000ffff, 0xff00ffff, 0x00ffffff, 0xffffffff
};

/* glyphs (depth 1) at x and width multiples of 8: two words a source byte; anything else to cfb.
 * Ф10: +3 % chars/s on tty1 against cfb_imageblit (the vt / fbcon code is the most of the time) */
static void kgfb_imageblit(struct fb_info *info, const struct fb_image *image)
{
	u32 ct[16], fg, bg, eor;
	u32 n = image->width >> 3, h = image->height, i, pitch;
	const u8 *s = image->data;
	u8 __iomem *row;

	if (image->depth != 1 || (image->dx | image->width) & 7 ||
	    info->state != FBINFO_STATE_RUNNING) {
		cfb_imageblit(info, image);
		return;
	}
	/* the source lines as fbcon packs them (bit_putcs, soft_cursor): bytes rounded up to the scan alignment */
	pitch = (n + info->pixmap.scan_align - 1) & ~(info->pixmap.scan_align - 1);
	fg = (image->fg_color & 0xff) * 0x01010101;
	bg = (image->bg_color & 0xff) * 0x01010101;
	eor = fg ^ bg;
	for (i = 0; i < 16; i++)
		ct[i] = (kgfb_tab[i] & eor) ^ bg;
	row = info->screen_base + image->dy * KGFB_W + image->dx;
	while (h--) {
		u32 __iomem *d = (u32 __iomem *)row;
		const u8 *p = s;

		for (i = n; i; i--, p++, d += 2) {
			u32 b = *p;

			__raw_writel(ct[b >> 4], d);
			__raw_writel(ct[b & 15], d + 1);
		}
		row += KGFB_W;
		s += pitch;
	}
}

static const struct fb_ops kgfb_ops = {
	.owner		= THIS_MODULE,
	__FB_DEFAULT_IOMEM_OPS_RDWR,
	.fb_fillrect	= cfb_fillrect,
	.fb_copyarea	= cfb_copyarea,
	.fb_imageblit	= kgfb_imageblit,
	__FB_DEFAULT_IOMEM_OPS_MMAP,
	.fb_check_var	= kgfb_check_var,
	.fb_setcolreg	= kgfb_setcolreg,
	.fb_pan_display	= kgfb_pan_display,
	.fb_blank	= kgfb_blank,
};

static int kgfb_probe(struct platform_device *pdev)
{
	struct fb_info *info;
	struct kgfb *kg;
	struct resource *mem;
	int ret;

	info = framebuffer_alloc(sizeof(*kg), &pdev->dev);
	if (!info)
		return -ENOMEM;
	kg = info->par;
	platform_set_drvdata(pdev, info);

	mem = platform_get_resource(pdev, IORESOURCE_MEM, 0);
	if (!mem || resource_size(mem) < KGFB_W * KGFB_VH) {
		ret = -EINVAL;
		goto err;
	}
	info->screen_base = devm_ioremap(&pdev->dev, mem->start, KGFB_W * KGFB_VH);
	kg->regs = devm_platform_ioremap_resource(pdev, 1);
	if (!info->screen_base || IS_ERR(kg->regs)) {
		ret = -ENOMEM;
		goto err;
	}

	strscpy(info->fix.id, "kgfb", sizeof(info->fix.id));
	info->fix.type = FB_TYPE_PACKED_PIXELS;
	info->fix.visual = FB_VISUAL_PSEUDOCOLOR;
	info->fix.smem_start = mem->start;
	info->fix.smem_len = KGFB_W * KGFB_VH;
	info->fix.line_length = KGFB_W;
	info->fix.ypanstep = 1;
	info->fix.ywrapstep = 1;
	info->fix.accel = FB_ACCEL_NONE;

	info->var.xres = info->var.xres_virtual = KGFB_W;
	info->var.yres = KGFB_H;
	info->var.yres_virtual = KGFB_VH;
	info->var.bits_per_pixel = 8;
	info->var.red.length = info->var.green.length = info->var.blue.length = 8;
	info->var.activate = FB_ACTIVATE_NOW;
	info->var.height = info->var.width = -1;
	info->var.vmode = FB_VMODE_NONINTERLACED;
	/* 25.175 MHz nominal (25 MHz here): 800 x 525 */
	info->var.pixclock = 40000;
	info->var.left_margin = 48;
	info->var.right_margin = 16;
	info->var.hsync_len = 96;
	info->var.upper_margin = 33;
	info->var.lower_margin = 10;
	info->var.vsync_len = 2;

	info->fbops = &kgfb_ops;
	info->pseudo_palette = kg->pseudo_palette;
	/* the SRAM reads as fast as it writes: fbcon scrolls by YOFF and moves the rest (no redraw) */
	info->flags = FBINFO_HWACCEL_YWRAP | FBINFO_HWACCEL_YPAN | FBINFO_READS_FAST;

	ret = fb_alloc_cmap(&info->cmap, 256, 0);
	if (ret)
		goto err;

	/* a clean frame from line 0, then show it */
	memset_io(info->screen_base, 0, KGFB_W * KGFB_VH);
	writel(0, kg->regs + KGFB_YOFF);
	writel(1, kg->regs + KGFB_CTRL);

	ret = register_framebuffer(info);
	if (ret)
		goto err_cmap;
	fb_info(info, "%dx%d, 8 bpp, %d lines (ywrap), frame at %pa\n", KGFB_W, KGFB_H, KGFB_VH, &mem->start);
	return 0;

err_cmap:
	fb_dealloc_cmap(&info->cmap);
err:
	framebuffer_release(info);
	return ret;
}

static void kgfb_remove(struct platform_device *pdev)
{
	struct fb_info *info = platform_get_drvdata(pdev);
	struct kgfb *kg = info->par;

	unregister_framebuffer(info);
	writel(0, kg->regs + KGFB_CTRL);
	fb_dealloc_cmap(&info->cmap);
	framebuffer_release(info);
}

static const struct of_device_id kgfb_of_match[] = {
	{ .compatible = "karabas,fb" },
	{ }
};
MODULE_DEVICE_TABLE(of, kgfb_of_match);

static struct platform_driver kgfb_driver = {
	.driver = {
		.name = "kgfb",
		.of_match_table = kgfb_of_match,
	},
	.probe = kgfb_probe,
	.remove = kgfb_remove,
};
module_platform_driver(kgfb_driver);

MODULE_DESCRIPTION("Karabas Linux core screen (640x480, 8 bpp, palette, ywrap)");
MODULE_LICENSE("GPL");
