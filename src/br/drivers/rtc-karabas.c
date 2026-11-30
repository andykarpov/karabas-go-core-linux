// SPDX-License-Identifier: GPL-2.0
/*
 * rtc-karabas: the clock of the board for the Karabas Linux core (karabas-go-core-linux, src/rtl/lx_rtc.v): the
 * DS1307 registers the board firmware keeps for the core (one 32-bit word per register, the value in bits 7..0):
 * 0 seconds (bit 7 clock halt), 1 minutes, 2 hours (bit 6 12-hour mode, bit 5 PM there), 3 day of the week
 * (1..7), 4 date, 5 month, 6 year (00..99 = 2000..2099), all BCD. A write goes to the firmware, which sets the clock
 * of the board.
 */
#include <linux/bcd.h>
#include <linux/io.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/rtc.h>

struct karabas_rtc {
	void __iomem *base;
	struct rtc_device *rtc;
};

static u8 kr_rd(struct karabas_rtc *kr, int reg)
{
	return readl(kr->base + 4 * reg) & 0xff;
}

static int karabas_rtc_read_time(struct device *dev, struct rtc_time *tm)
{
	struct karabas_rtc *kr = dev_get_drvdata(dev);
	u8 r[7];
	int i, tries;
	u8 hr;

	/* read until the seconds did not change under the reading (the firmware updates the registers every 500 ms) */
	for (tries = 0; tries < 3; tries++) {
		for (i = 0; i < 7; i++)
			r[i] = kr_rd(kr, i);
		if (kr_rd(kr, 0) == r[0])
			break;
	}
	tm->tm_sec = bcd2bin(r[0] & 0x7f);
	tm->tm_min = bcd2bin(r[1] & 0x7f);
	hr = r[2];
	if (hr & 0x40) {		/* 12-hour mode */
		tm->tm_hour = bcd2bin(hr & 0x1f) % 12;
		if (hr & 0x20)
			tm->tm_hour += 12;
	} else
		tm->tm_hour = bcd2bin(hr & 0x3f);
	tm->tm_wday = (bcd2bin(r[3] & 0x07) + 6) % 7;	/* 1..7 (Sunday 1) -> 0..6 */
	tm->tm_mday = bcd2bin(r[4] & 0x3f);
	tm->tm_mon = bcd2bin(r[5] & 0x1f) - 1;
	tm->tm_year = bcd2bin(r[6]) + 100;
	return 0;
}

static int karabas_rtc_set_time(struct device *dev, struct rtc_time *tm)
{
	struct karabas_rtc *kr = dev_get_drvdata(dev);

	if (tm->tm_year < 100 || tm->tm_year > 199)
		return -EINVAL;
	writel(bin2bcd(tm->tm_sec), kr->base + 0);
	writel(bin2bcd(tm->tm_min), kr->base + 4);
	writel(bin2bcd(tm->tm_hour), kr->base + 8);
	writel(bin2bcd(tm->tm_wday + 1), kr->base + 12);
	writel(bin2bcd(tm->tm_mday), kr->base + 16);
	writel(bin2bcd(tm->tm_mon + 1), kr->base + 20);
	writel(bin2bcd(tm->tm_year - 100), kr->base + 24);
	return 0;
}

static const struct rtc_class_ops karabas_rtc_ops = {
	.read_time	= karabas_rtc_read_time,
	.set_time	= karabas_rtc_set_time,
};

static int karabas_rtc_probe(struct platform_device *pdev)
{
	struct karabas_rtc *kr;

	kr = devm_kzalloc(&pdev->dev, sizeof(*kr), GFP_KERNEL);
	if (!kr)
		return -ENOMEM;
	kr->base = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(kr->base))
		return PTR_ERR(kr->base);
	platform_set_drvdata(pdev, kr);
	kr->rtc = devm_rtc_allocate_device(&pdev->dev);
	if (IS_ERR(kr->rtc))
		return PTR_ERR(kr->rtc);
	kr->rtc->ops = &karabas_rtc_ops;
	kr->rtc->range_min = RTC_TIMESTAMP_BEGIN_2000;
	kr->rtc->range_max = RTC_TIMESTAMP_END_2099;
	return devm_rtc_register_device(kr->rtc);
}

static const struct of_device_id karabas_rtc_of_match[] = {
	{ .compatible = "karabas,rtc" },
	{ }
};
MODULE_DEVICE_TABLE(of, karabas_rtc_of_match);

static struct platform_driver karabas_rtc_driver = {
	.probe		= karabas_rtc_probe,
	.driver		= {
		.name		= "rtc-karabas",
		.of_match_table	= karabas_rtc_of_match,
	},
};
module_platform_driver(karabas_rtc_driver);

MODULE_DESCRIPTION("Karabas Linux core clock (the DS1307 registers of the board firmware)");
MODULE_LICENSE("GPL");
