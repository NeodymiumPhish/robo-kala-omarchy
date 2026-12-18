// SPDX-License-Identifier: GPL-2.0-only
/*
 * Generated with linux-mdss-dsi-panel-driver-generator from vendor device tree.
 * Copyright (c) 2024 David Wronek <david@mainlining.org>
 *
 * DRAFT (tw220): adds a second variant for the Sharp N1 panel
 * used in the Robo & Kala / Ntmer TW220. The variant data comes from the
 * panel XML embedded in the TW220 DSDT (\_SB.GPU0._ROM) and the brightness
 * encoding from \_SB.GPU0.BLCP. Not yet tested on hardware.
 */

#include <linux/backlight.h>
#include <linux/delay.h>
#include <linux/gpio/consumer.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/of_device.h>
#include <linux/of_graph.h>
#include <linux/regulator/consumer.h>

#include <video/mipi_display.h>

#include <drm/drm_mipi_dsi.h>
#include <drm/drm_modes.h>
#include <drm/drm_panel.h>
#include <drm/drm_probe_helper.h>

#define RM69380_MAX_SUPPLIES	3

struct rm69380_panel;

struct rm69380_desc {
	const struct drm_display_mode *mode;
	int (*on)(struct rm69380_panel *ctx);
	void (*off)(struct rm69380_panel *ctx);
	void (*reset)(struct rm69380_panel *ctx);
	/* Supplies, enabled in this order and disabled in reverse. */
	const char * const *supply_names;
	const unsigned int *supply_post_delay_ms;
	unsigned int num_supplies;
	unsigned long mode_flags;
	u16 max_brightness;
	u16 default_brightness;
	u16 min_brightness;	/* smallest non-zero level the panel accepts */
	bool readback_brightness;
	/*
	 * Bonded links with qcom,sync-dual-dsi: msm only queues a command sent
	 * on DSI_0 and transmits on both links when DSI_1 sends it, so every
	 * command must go out on dsi[0] and then dsi[1].
	 */
	bool dual_cmds;
};

struct rm69380_panel {
	struct drm_panel panel;
	struct mipi_dsi_device *dsi[2];
	struct regulator_bulk_data supplies[RM69380_MAX_SUPPLIES];
	struct gpio_desc *reset_gpio;
	const struct rm69380_desc *desc;
};

static inline
struct rm69380_panel *to_rm69380_panel(struct drm_panel *panel)
{
	return container_of(panel, struct rm69380_panel, panel);
}

static void rm69380_set_lpm(struct rm69380_panel *ctx, bool lpm)
{
	int i;

	for (i = 0; i < ARRAY_SIZE(ctx->dsi); i++) {
		if (!ctx->dsi[i])
			continue;
		if (lpm)
			ctx->dsi[i]->mode_flags |= MIPI_DSI_MODE_LPM;
		else
			ctx->dsi[i]->mode_flags &= ~MIPI_DSI_MODE_LPM;
	}
}

/* ---------------------------------------------------------------------- */
/* Lenovo J716F (EDO) - unchanged from upstream                            */
/* ---------------------------------------------------------------------- */

static void rm69380_edo_reset(struct rm69380_panel *ctx)
{
	gpiod_set_value_cansleep(ctx->reset_gpio, 0);
	usleep_range(15000, 16000);
	gpiod_set_value_cansleep(ctx->reset_gpio, 1);
	usleep_range(10000, 11000);
	gpiod_set_value_cansleep(ctx->reset_gpio, 0);
	msleep(30);
}

static int rm69380_edo_on(struct rm69380_panel *ctx)
{
	struct mipi_dsi_multi_context dsi_ctx = { .dsi = ctx->dsi[0] };

	rm69380_set_lpm(ctx, true);

	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xfe, 0xd4);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x00, 0x80);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xfe, 0xd0);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x48, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xfe, 0x26);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x75, 0x3f);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0x1d, 0x1a);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xfe, 0x00);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, MIPI_DCS_WRITE_CONTROL_DISPLAY, 0x28);
	mipi_dsi_dcs_write_seq_multi(&dsi_ctx, 0xc2, 0x08);

	mipi_dsi_dcs_set_tear_on_multi(&dsi_ctx, MIPI_DSI_DCS_TEAR_MODE_VBLANK);
	mipi_dsi_dcs_exit_sleep_mode_multi(&dsi_ctx);
	mipi_dsi_msleep(&dsi_ctx, 20);

	mipi_dsi_dcs_set_display_on_multi(&dsi_ctx);
	mipi_dsi_msleep(&dsi_ctx, 36);

	return dsi_ctx.accum_err;
}

static void rm69380_edo_off(struct rm69380_panel *ctx)
{
	struct mipi_dsi_multi_context dsi_ctx = { .dsi = ctx->dsi[0] };

	rm69380_set_lpm(ctx, false);

	mipi_dsi_dcs_set_display_off_multi(&dsi_ctx);
	mipi_dsi_msleep(&dsi_ctx, 35);
	mipi_dsi_dcs_enter_sleep_mode_multi(&dsi_ctx);
	mipi_dsi_msleep(&dsi_ctx, 20);
}

static const struct drm_display_mode rm69380_edo_mode = {
	.clock = (2560 + 32 + 12 + 38) * (1600 + 20 + 4 + 8) * 90 / 1000,
	.hdisplay = 2560,
	.hsync_start = 2560 + 32,
	.hsync_end = 2560 + 32 + 12,
	.htotal = 2560 + 32 + 12 + 38,
	.vdisplay = 1600,
	.vsync_start = 1600 + 20,
	.vsync_end = 1600 + 20 + 4,
	.vtotal = 1600 + 20 + 4 + 8,
	.width_mm = 248,
	.height_mm = 155,
	.type = DRM_MODE_TYPE_DRIVER,
};

static const char * const rm69380_edo_supplies[] = { "vddio", "avdd" };
static const unsigned int rm69380_edo_supply_delays[] = { 0, 0 };

static const struct rm69380_desc rm69380_edo_desc = {
	.mode = &rm69380_edo_mode,
	.on = rm69380_edo_on,
	.off = rm69380_edo_off,
	.reset = rm69380_edo_reset,
	.supply_names = rm69380_edo_supplies,
	.supply_post_delay_ms = rm69380_edo_supply_delays,
	.num_supplies = ARRAY_SIZE(rm69380_edo_supplies),
	.mode_flags = MIPI_DSI_MODE_VIDEO_BURST | MIPI_DSI_CLOCK_NON_CONTINUOUS,
	.max_brightness = 2047,
	.default_brightness = 511,
	.readback_brightness = true,
};

/* ---------------------------------------------------------------------- */
/* Sharp N1 (Robo & Kala / Ntmer TW220)                                    */
/*                                                                         */
/* Source: <DSIInitSequence>/<DSITermSequence> in the TW220 DSDT panel     */
/* XML. Windows prefixes the sequence with "FD 03" (send to both DSI      */
/* links). With qcom,sync-dual-dsi, msm transmits on both links only when */
/* DSI_1 sends, so every command goes out via mipi_dsi_dual().            */
/* ---------------------------------------------------------------------- */

static void rm69380_sharp_n1_reset(struct rm69380_panel *ctx)
{
	/* <Display1Reset1Info>DSI_PANEL_RESET, 0, 8000, 1: active low, 8 ms */
	gpiod_set_value_cansleep(ctx->reset_gpio, 1);
	usleep_range(8000, 9000);
	gpiod_set_value_cansleep(ctx->reset_gpio, 0);
	/* "FF 32" at the start of the init sequence: wait 50 ms */
	msleep(50);
}

static int rm69380_sharp_n1_on(struct rm69380_panel *ctx)
{
	struct mipi_dsi_multi_context dsi_ctx = { .dsi = NULL };
	struct mipi_dsi_device *d0 = ctx->dsi[0], *d1 = ctx->dsi[1];

	/* <DSIPacketTransferHS>False: init commands go out in LP mode */
	rm69380_set_lpm(ctx, true);

#define W(...) mipi_dsi_dual_dcs_write_seq_multi(&dsi_ctx, d0, d1, __VA_ARGS__)
	W(0xfe, 0xd1);
	W(0xd3, 0x00);
	W(0xd0, 0x00);
	W(0xd2, 0x00);
	W(0xd4, 0x00);
	W(0xb4, 0x01);
	W(0xfe, 0xa1);
	W(0xb1, 0x04);
	W(0xcd, 0x6b);
	W(0xce, 0xbb);
	W(0xfe, 0x40);
	W(0xb3, 0x08);
	W(0xfe, 0x26);
	W(0x32, 0x07);
	W(0xfe, 0xfd);
	W(0x80, 0x04);
	W(0x83, 0x00);
	W(0xfe, 0xd0);
	W(0x7e, 0x80);
	W(0xfe, 0xd2);
	W(0x23, 0x56);
	W(0xfe, 0xa1);
	W(0xb3, 0x3f);
	W(0xe3, 0x03);
	W(0xc3, 0x83);
	W(0xc4, 0xff);
	W(0xc5, 0x5f);
	W(0xfe, 0xfd);
	W(0xee, 0x00);
	W(0xef, 0x00);
	W(0xfe, 0xa0);
	W(0x40, 0x3c);	/* 60 Hz */
	W(0xfe, 0x00);	/* back to user page */
	W(MIPI_DCS_WRITE_CONTROL_DISPLAY, 0x28);
	W(0xc2, 0x08);
	mipi_dsi_dual(mipi_dsi_dcs_set_tear_on_multi, &dsi_ctx, d0, d1,
		      MIPI_DSI_DCS_TEAR_MODE_VBLANK);
	/* "39 51 00 00": brightness 0 until the backlight core sets it */
	W(MIPI_DCS_SET_DISPLAY_BRIGHTNESS, 0x00, 0x00);
	mipi_dsi_dual(mipi_dsi_dcs_exit_sleep_mode_multi, &dsi_ctx, d0, d1);
	mipi_dsi_msleep(&dsi_ctx, 112);				/* FF 70 */
	mipi_dsi_dual(mipi_dsi_dcs_set_display_on_multi, &dsi_ctx, d0, d1);
	mipi_dsi_msleep(&dsi_ctx, 48);				/* FF 30 */
#undef W

	return dsi_ctx.accum_err;
}

static void rm69380_sharp_n1_off(struct rm69380_panel *ctx)
{
	struct mipi_dsi_multi_context dsi_ctx = { .dsi = NULL };
	struct mipi_dsi_device *d0 = ctx->dsi[0], *d1 = ctx->dsi[1];

	rm69380_set_lpm(ctx, false);

	mipi_dsi_dual_dcs_write_seq_multi(&dsi_ctx, d0, d1, 0xfe, 0x00);
	mipi_dsi_dual(mipi_dsi_dcs_set_display_off_multi, &dsi_ctx, d0, d1);
	mipi_dsi_msleep(&dsi_ctx, 40);				/* FF 28 */
	mipi_dsi_dual(mipi_dsi_dcs_enter_sleep_mode_multi, &dsi_ctx, d0, d1);
	mipi_dsi_msleep(&dsi_ctx, 40);				/* FF 28 */
}

/*
 * Full-width mode: in bonded mode, msm halves the horizontal timings for
 * each link, so the panel must report 2560 (not 1280 per link).
 */
static const struct drm_display_mode rm69380_sharp_n1_mode = {
	.clock = (2560 + 32 + 12 + 38) * (1600 + 20 + 4 + 8) * 60 / 1000,
	.hdisplay = 2560,
	.hsync_start = 2560 + 32,
	.hsync_end = 2560 + 32 + 12,
	.htotal = 2560 + 32 + 12 + 38,
	.vdisplay = 1600,
	.vsync_start = 1600 + 20,
	.vsync_end = 1600 + 20 + 4,
	.vtotal = 1600 + 20 + 4 + 8,
	/* TODO: measure the active area; the DSDT EDID sizes are bogus. */
	.width_mm = 0,
	.height_mm = 0,
	.type = DRM_MODE_TYPE_DRIVER | DRM_MODE_TYPE_PREFERRED,
};

/*
 * Order and delays from the display PEP power-up sequence (aeob
 * qcdxkmext8280_QRD_part2): vddio (LDO2B) first, then TLMM 55 (avdd)
 * + 15 ms, then TLMM 25 (avee) + 5 ms. LDO3B/LDO6B belong to the DSI
 * controller/PHY (vdda/vdds), not the panel.
 */
static const char * const rm69380_sharp_n1_supplies[] = { "vddio", "avdd", "avee" };
static const unsigned int rm69380_sharp_n1_supply_delays[] = { 0, 15, 5 };

static const struct rm69380_desc rm69380_sharp_n1_desc = {
	.mode = &rm69380_sharp_n1_mode,
	.on = rm69380_sharp_n1_on,
	.off = rm69380_sharp_n1_off,
	.reset = rm69380_sharp_n1_reset,
	.supply_names = rm69380_sharp_n1_supplies,
	.supply_post_delay_ms = rm69380_sharp_n1_supply_delays,
	.num_supplies = ARRAY_SIZE(rm69380_sharp_n1_supplies),
	/* <DSITrafficMode>1: non-burst with sync events */
	.mode_flags = MIPI_DSI_MODE_VIDEO | MIPI_DSI_CLOCK_NON_CONTINUOUS,
	/* \_SB.GPU0.BLCP: value = millinits / 92, clamped to [0x1b, 0xfff] */
	.max_brightness = 4095,
	.default_brightness = 2047,
	.min_brightness = 27,
	/* Reading back over bonded video-mode DSI is unreliable; skip it. */
	.readback_brightness = false,
	.dual_cmds = true,
};

/* ---------------------------------------------------------------------- */
/* Common                                                                  */
/* ---------------------------------------------------------------------- */

static int rm69380_power_on(struct rm69380_panel *ctx)
{
	const struct rm69380_desc *desc = ctx->desc;
	int i, ret;

	for (i = 0; i < desc->num_supplies; i++) {
		ret = regulator_enable(ctx->supplies[i].consumer);
		if (ret < 0)
			goto err;
		if (desc->supply_post_delay_ms[i])
			msleep(desc->supply_post_delay_ms[i]);
	}

	return 0;

err:
	while (--i >= 0)
		regulator_disable(ctx->supplies[i].consumer);
	return ret;
}

static void rm69380_power_off(struct rm69380_panel *ctx)
{
	int i;

	for (i = ctx->desc->num_supplies - 1; i >= 0; i--) {
		regulator_disable(ctx->supplies[i].consumer);
		usleep_range(5000, 6000);
	}
}

static int rm69380_prepare(struct drm_panel *panel)
{
	struct rm69380_panel *ctx = to_rm69380_panel(panel);
	int ret;

	ret = rm69380_power_on(ctx);
	if (ret < 0)
		return ret;

	ctx->desc->reset(ctx);

	ret = ctx->desc->on(ctx);
	if (ret < 0) {
		dev_err(panel->dev, "Failed to initialize panel: %d\n", ret);
		gpiod_set_value_cansleep(ctx->reset_gpio, 1);
		rm69380_power_off(ctx);
	}

	return ret;
}

static int rm69380_unprepare(struct drm_panel *panel)
{
	struct rm69380_panel *ctx = to_rm69380_panel(panel);

	ctx->desc->off(ctx);

	gpiod_set_value_cansleep(ctx->reset_gpio, 1);
	rm69380_power_off(ctx);

	return 0;
}

static int rm69380_get_modes(struct drm_panel *panel,
			     struct drm_connector *connector)
{
	struct rm69380_panel *ctx = to_rm69380_panel(panel);

	return drm_connector_helper_get_modes_fixed(connector, ctx->desc->mode);
}

static const struct drm_panel_funcs rm69380_panel_funcs = {
	.prepare = rm69380_prepare,
	.unprepare = rm69380_unprepare,
	.get_modes = rm69380_get_modes,
};

static int rm69380_bl_update_status(struct backlight_device *bl)
{
	struct mipi_dsi_device *dsi = bl_get_data(bl);
	struct rm69380_panel *ctx = mipi_dsi_get_drvdata(dsi);
	u16 brightness = backlight_get_brightness(bl);
	int ret;

	if (brightness && brightness < ctx->desc->min_brightness)
		brightness = ctx->desc->min_brightness;

	rm69380_set_lpm(ctx, false);

	if (ctx->desc->dual_cmds) {
		/* dsi[0] only queues; dsi[1] transmits on both links */
		ret = mipi_dsi_dcs_set_display_brightness_large(ctx->dsi[0], brightness);
		if (ret >= 0)
			ret = mipi_dsi_dcs_set_display_brightness_large(ctx->dsi[1], brightness);
	} else {
		ret = mipi_dsi_dcs_set_display_brightness_large(dsi, brightness);
	}
	if (ret < 0)
		return ret;

	rm69380_set_lpm(ctx, true);

	return 0;
}

static int rm69380_bl_get_brightness(struct backlight_device *bl)
{
	struct mipi_dsi_device *dsi = bl_get_data(bl);
	struct rm69380_panel *ctx = mipi_dsi_get_drvdata(dsi);
	u16 brightness;
	int ret;

	if (!ctx->desc->readback_brightness)
		return bl->props.brightness;

	rm69380_set_lpm(ctx, false);

	ret = mipi_dsi_dcs_get_display_brightness_large(dsi, &brightness);
	if (ret < 0)
		return ret;

	rm69380_set_lpm(ctx, true);

	return brightness;
}

static const struct backlight_ops rm69380_bl_ops = {
	.update_status = rm69380_bl_update_status,
	.get_brightness = rm69380_bl_get_brightness,
};

static struct backlight_device *
rm69380_create_backlight(struct rm69380_panel *ctx, struct mipi_dsi_device *dsi)
{
	struct device *dev = &dsi->dev;
	const struct backlight_properties props = {
		.type = BACKLIGHT_RAW,
		.brightness = ctx->desc->default_brightness,
		.max_brightness = ctx->desc->max_brightness,
	};

	return devm_backlight_device_register(dev, dev_name(dev), dev, dsi,
					      &rm69380_bl_ops, &props);
}

static int rm69380_probe(struct mipi_dsi_device *dsi)
{
	struct mipi_dsi_host *dsi_sec_host;
	struct rm69380_panel *ctx;
	struct device *dev = &dsi->dev;
	struct device_node *dsi_sec;
	int ret, i;

	ctx = devm_drm_panel_alloc(dev, struct rm69380_panel, panel,
				   &rm69380_panel_funcs,
				   DRM_MODE_CONNECTOR_DSI);
	if (IS_ERR(ctx))
		return PTR_ERR(ctx);

	ctx->desc = of_device_get_match_data(dev);
	if (!ctx->desc)
		return -ENODEV;

	for (i = 0; i < ctx->desc->num_supplies; i++)
		ctx->supplies[i].supply = ctx->desc->supply_names[i];
	ret = devm_regulator_bulk_get(dev, ctx->desc->num_supplies,
				      ctx->supplies);
	if (ret < 0)
		return dev_err_probe(dev, ret, "Failed to get regulators\n");

	/*
	 * GPIOD_OUT_LOW (deasserted) so a panel that UEFI left running keeps
	 * running until the first prepare; upstream EDO uses OUT_HIGH.
	 * TODO: make this per-variant before sending upstream.
	 */
	ctx->reset_gpio = devm_gpiod_get(dev, "reset", GPIOD_OUT_LOW);
	if (IS_ERR(ctx->reset_gpio))
		return dev_err_probe(dev, PTR_ERR(ctx->reset_gpio),
				     "Failed to get reset-gpios\n");

	dsi_sec = of_graph_get_remote_node(dsi->dev.of_node, 1, -1);

	if (dsi_sec) {
		const struct mipi_dsi_device_info info = { "RM69380 DSI1", 0,
							   dsi_sec };

		dsi_sec_host = of_find_mipi_dsi_host_by_node(dsi_sec);
		of_node_put(dsi_sec);
		if (!dsi_sec_host)
			return dev_err_probe(dev, -EPROBE_DEFER,
					     "Cannot get secondary DSI host\n");

		ctx->dsi[1] =
			devm_mipi_dsi_device_register_full(dev, dsi_sec_host, &info);
		if (IS_ERR(ctx->dsi[1]))
			return dev_err_probe(dev, PTR_ERR(ctx->dsi[1]),
					     "Cannot get secondary DSI node\n");

		mipi_dsi_set_drvdata(ctx->dsi[1], ctx);
	}

	ctx->dsi[0] = dsi;
	mipi_dsi_set_drvdata(dsi, ctx);

	ctx->panel.prepare_prev_first = true;

	ctx->panel.backlight = rm69380_create_backlight(ctx, dsi);
	if (IS_ERR(ctx->panel.backlight))
		return dev_err_probe(dev, PTR_ERR(ctx->panel.backlight),
				     "Failed to create backlight\n");

	drm_panel_add(&ctx->panel);

	for (i = 0; i < ARRAY_SIZE(ctx->dsi); i++) {
		if (!ctx->dsi[i])
			continue;

		dev_dbg(&ctx->dsi[i]->dev, "Binding DSI %d\n", i);

		ctx->dsi[i]->lanes = 4;
		ctx->dsi[i]->format = MIPI_DSI_FMT_RGB888;
		ctx->dsi[i]->mode_flags = ctx->desc->mode_flags;

		ret = devm_mipi_dsi_attach(dev, ctx->dsi[i]);
		if (ret < 0) {
			drm_panel_remove(&ctx->panel);
			return dev_err_probe(dev, ret,
					     "Failed to attach to DSI%d\n", i);
		}
	}

	return 0;
}

static void rm69380_remove(struct mipi_dsi_device *dsi)
{
	struct rm69380_panel *ctx = mipi_dsi_get_drvdata(dsi);

	drm_panel_remove(&ctx->panel);
}

static const struct of_device_id rm69380_of_match[] = {
	{ .compatible = "lenovo,j716f-edo-rm69380", .data = &rm69380_edo_desc },
	/* Compatible name is a placeholder until the panel vendor is confirmed. */
	{ .compatible = "ntmer,tw220-sharp-rm69380", .data = &rm69380_sharp_n1_desc },
	{ /* sentinel */ }
};
MODULE_DEVICE_TABLE(of, rm69380_of_match);

static struct mipi_dsi_driver rm69380_panel_driver = {
	.probe = rm69380_probe,
	.remove = rm69380_remove,
	.driver = {
		.name = "panel-raydium-rm69380",
		.of_match_table = rm69380_of_match,
	},
};
module_mipi_dsi_driver(rm69380_panel_driver);

MODULE_AUTHOR("David Wronek <david@mainlining.org");
MODULE_DESCRIPTION("DRM driver for Raydium RM69380-equipped DSI panels");
MODULE_LICENSE("GPL");
