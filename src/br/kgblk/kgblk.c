// SPDX-License-Identifier: GPL-2.0
/*
 * kgblk: the disk of the Karabas Linux core (karabas-go-core-linux, src/rtl/lx_blk.v): an image file on the SD card
 * of the board, mounted by the board firmware (the OSD item Disk); the CPU moves the sectors through a buffer of
 * 512 bytes, one request at a time, the end signalled by an interrupt.
 *
 * Registers (32 bit): 000 LBA, 004 CMD (bit 0 read, bit 1 write), 008 STAT (bit 0 busy, bit 1 error, bit 2 done:
 * cleared by this read), 00c SIZE (sectors, 0 = no image), 010 MOUNTS (bits 7..0 a count, bit 8 write protected),
 * 014 IRQ_EN (bit 0), 800..9ff the sector buffer.
 *
 * A bio-based disk: /dev/kgblk0 (a whole ext4 image; partitions, if any: kgblk0p1 ...). The size is looked at
 * every 2 s: another image chosen in the OSD changes the capacity (and the media) of the disk.
 */
#define pr_fmt(fmt) KBUILD_MODNAME ": " fmt
#include <linux/blkdev.h>
#include <linux/completion.h>
#include <linux/highmem.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/workqueue.h>

#define KGBLK_LBA	0x000
#define KGBLK_CMD	0x004
#define KGBLK_STAT	0x008
#define KGBLK_SIZE	0x00c
#define KGBLK_MOUNTS	0x010
#define KGBLK_IRQ_EN	0x014
#define KGBLK_BUF	0x800

#define KGBLK_CMD_READ	BIT(0)
#define KGBLK_CMD_WRITE	BIT(1)
#define KGBLK_ST_BUSY	BIT(0)
#define KGBLK_ST_ERR	BIT(1)
#define KGBLK_ST_DONE	BIT(2)

#define KGBLK_TIMEOUT	msecs_to_jiffies(3000)

struct kgblk {
	void __iomem *base;
	struct gendisk *disk;
	struct mutex lock;		/* one request at a time */
	struct completion done;
	u32 stat;			/* STAT read by the irq handler */
	u32 mounts;
	struct delayed_work watch;
};

static irqreturn_t kgblk_irq(int irq, void *data)
{
	struct kgblk *kb = data;
	u32 st = readl(kb->base + KGBLK_STAT);	/* clears done: the irq line drops */

	if (!(st & KGBLK_ST_DONE))
		return IRQ_NONE;
	kb->stat = st;
	complete(&kb->done);
	return IRQ_HANDLED;
}

/* one sector: buf (kernel address) <-> sector lba */
static int kgblk_sector(struct kgblk *kb, sector_t lba, void *buf, bool write)
{
	u32 *w = buf;
	int i;

	if (write)
		for (i = 0; i < 128; i++)
			writel(w[i], kb->base + KGBLK_BUF + 4 * i);
	reinit_completion(&kb->done);
	writel((u32)lba, kb->base + KGBLK_LBA);
	writel(write ? KGBLK_CMD_WRITE : KGBLK_CMD_READ, kb->base + KGBLK_CMD);
	if (!wait_for_completion_timeout(&kb->done, KGBLK_TIMEOUT)) {
		pr_err("sector %llu %s: timeout (stat %x)\n", (unsigned long long)lba, write ? "write" : "read",
		       readl(kb->base + KGBLK_STAT));
		return -EIO;
	}
	if (kb->stat & KGBLK_ST_ERR)
		return -EIO;
	if (!write)
		for (i = 0; i < 128; i++)
			w[i] = readl(kb->base + KGBLK_BUF + 4 * i);
	return 0;
}

static void kgblk_submit_bio(struct bio *bio)
{
	struct kgblk *kb = bio->bi_bdev->bd_disk->private_data;
	bool write = op_is_write(bio_op(bio));
	sector_t lba = bio->bi_iter.bi_sector;
	struct bio_vec bv;
	struct bvec_iter iter;
	int err = 0;

	switch (bio_op(bio)) {
	case REQ_OP_READ:
	case REQ_OP_WRITE:
		break;
	case REQ_OP_FLUSH:
		bio_endio(bio);		/* every write is on the card when it completes */
		return;
	default:
		bio_io_error(bio);
		return;
	}

	mutex_lock(&kb->lock);
	bio_for_each_segment(bv, bio, iter) {
		u8 *p = bvec_kmap_local(&bv);
		unsigned int off;

		for (off = 0; off < bv.bv_len && !err; off += SECTOR_SIZE)
			err = kgblk_sector(kb, lba++, p + off, write);
		if (!write)
			flush_dcache_page(bv.bv_page);
		kunmap_local(p);
		if (err)
			break;
	}
	mutex_unlock(&kb->lock);
	if (err)
		bio_io_error(bio);
	else
		bio_endio(bio);
}

static const struct block_device_operations kgblk_fops = {
	.owner		= THIS_MODULE,
	.submit_bio	= kgblk_submit_bio,
};

static void kgblk_update(struct kgblk *kb)
{
	u32 size = readl(kb->base + KGBLK_SIZE);
	u32 mounts = readl(kb->base + KGBLK_MOUNTS);

	if (mounts == kb->mounts && get_capacity(kb->disk) == size)
		return;
	kb->mounts = mounts;
	set_disk_ro(kb->disk, !!(mounts & BIT(8)));
	if (set_capacity_and_notify(kb->disk, size))
		pr_info("image: %u sectors (%u MB)%s\n", size, size >> 11, (mounts & BIT(8)) ? ", read only" : "");
}

static void kgblk_watch(struct work_struct *work)
{
	struct kgblk *kb = container_of(to_delayed_work(work), struct kgblk, watch);

	kgblk_update(kb);
	schedule_delayed_work(&kb->watch, 2 * HZ);
}

static int kgblk_probe(struct platform_device *pdev)
{
	struct queue_limits lim = {
		.logical_block_size	= SECTOR_SIZE,
		.physical_block_size	= SECTOR_SIZE,
		.max_hw_sectors		= 256,
	};
	struct kgblk *kb;
	int irq, err;

	kb = devm_kzalloc(&pdev->dev, sizeof(*kb), GFP_KERNEL);
	if (!kb)
		return -ENOMEM;
	kb->base = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(kb->base))
		return PTR_ERR(kb->base);
	mutex_init(&kb->lock);
	init_completion(&kb->done);
	INIT_DELAYED_WORK(&kb->watch, kgblk_watch);

	irq = platform_get_irq(pdev, 0);
	if (irq < 0)
		return irq;
	writel(0, kb->base + KGBLK_IRQ_EN);
	readl(kb->base + KGBLK_STAT);
	err = devm_request_irq(&pdev->dev, irq, kgblk_irq, 0, "kgblk", kb);
	if (err)
		return err;
	writel(1, kb->base + KGBLK_IRQ_EN);

	kb->disk = blk_alloc_disk(&lim, NUMA_NO_NODE);
	if (IS_ERR(kb->disk))
		return PTR_ERR(kb->disk);
	/* major 0, minors 0: a dynamic dev_t (BLOCK_EXT_MAJOR), partitions allowed */
	kb->disk->fops = &kgblk_fops;
	kb->disk->private_data = kb;
	strscpy(kb->disk->disk_name, "kgblk0", DISK_NAME_LEN);
	kb->mounts = readl(kb->base + KGBLK_MOUNTS);
	set_disk_ro(kb->disk, !!(kb->mounts & BIT(8)));
	set_capacity(kb->disk, readl(kb->base + KGBLK_SIZE));
	err = add_disk(kb->disk);
	if (err) {
		put_disk(kb->disk);
		return err;
	}
	platform_set_drvdata(pdev, kb);
	dev_info(&pdev->dev, "kgblk0: irq %d, image %llu sectors\n", irq, (unsigned long long)get_capacity(kb->disk));
	schedule_delayed_work(&kb->watch, 2 * HZ);
	return 0;
}

static void kgblk_remove(struct platform_device *pdev)
{
	struct kgblk *kb = platform_get_drvdata(pdev);

	cancel_delayed_work_sync(&kb->watch);
	del_gendisk(kb->disk);
	put_disk(kb->disk);
	writel(0, kb->base + KGBLK_IRQ_EN);
}

static const struct of_device_id kgblk_of_match[] = {
	{ .compatible = "karabas,blk" },
	{ }
};
MODULE_DEVICE_TABLE(of, kgblk_of_match);

static struct platform_driver kgblk_driver = {
	.probe		= kgblk_probe,
	.remove		= kgblk_remove,
	.driver		= {
		.name		= "kgblk",
		.of_match_table	= kgblk_of_match,
	},
};
module_platform_driver(kgblk_driver);

MODULE_DESCRIPTION("Karabas Linux core disk (an image file on the SD card)");
MODULE_LICENSE("GPL");
