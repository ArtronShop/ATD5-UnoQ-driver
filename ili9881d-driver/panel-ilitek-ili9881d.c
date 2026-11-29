// SPDX-License-Identifier: GPL-2.0
/*
 * DRM panel driver for ILI9881D-based MIPI-DSI panels.
 *
 * Example driver for an Arduino UNO Q display add-on board.
 * Target kernels: 6.15+ (uses devm_drm_panel_alloc and mipi_dsi_*_multi helpers).
 *
 * Panel: WKS50095 5.0" 720x1280, DSI, single 3.3 V VDD.
 * Two variants share the same init table:
 *   mycompany,wks50095         4 lanes, RGB888, 60 Hz
 *   mycompany,wks50095-2lane   2 lanes, RGB565, 52.7 Hz (the setup verified
 *                              on an ESP32-P4 with the same panel)
 */

#include <linux/delay.h>
#include <linux/gpio/consumer.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/regulator/consumer.h>

#include <drm/drm_connector.h>
#include <drm/drm_mipi_dsi.h>
#include <drm/drm_modes.h>
#include <drm/drm_panel.h>
#include <drm/drm_probe_helper.h>

/* ---------------------------------------------------------------------- */
/* Init table                                                             */
/* ---------------------------------------------------------------------- */

enum ili9881d_op {
	ILI9881D_SWITCH_PAGE,
	ILI9881D_COMMAND,
};

struct ili9881d_instr {
	enum ili9881d_op op;
	u8 cmd;
	u8 data;
};

#define ILI9881D_PAGE(p)	{ .op = ILI9881D_SWITCH_PAGE, .data = (p) }
#define ILI9881D_CMD(c, d)	{ .op = ILI9881D_COMMAND, .cmd = (c), .data = (d) }

struct ili9881d_desc {
	const struct ili9881d_instr *init;
	size_t init_len;
	const struct drm_display_mode *mode;
	unsigned int lanes;
	enum mipi_dsi_pixel_format format;
	unsigned long mode_flags;
};

/*
 * WKS50095 (HannStar 5.0" 720x1280, ILI9881D) init sequence.
 * Converted from vendor file HSD5.0_9881D.txt (written for an SSD2828 bridge).
 * The vendor file ends after the TE command, so sleep-out/display-on are
 * sent from ili9881d_prepare(). A duplicate page-1 switch was dropped.
 */
static const struct ili9881d_instr wks50095_init[] = {
	/* Page 3: GIP timing */
	ILI9881D_PAGE(3),
	ILI9881D_CMD(0x01, 0x00),
	ILI9881D_CMD(0x02, 0x00),
	ILI9881D_CMD(0x03, 0x73),
	ILI9881D_CMD(0x04, 0x00),
	ILI9881D_CMD(0x05, 0x00),
	ILI9881D_CMD(0x06, 0x0a),
	ILI9881D_CMD(0x07, 0x00),
	ILI9881D_CMD(0x08, 0x00),
	ILI9881D_CMD(0x09, 0x01),
	ILI9881D_CMD(0x0a, 0x00),
	ILI9881D_CMD(0x0b, 0x00),
	ILI9881D_CMD(0x0c, 0x01),
	ILI9881D_CMD(0x0d, 0x00),
	ILI9881D_CMD(0x0e, 0x00),
	ILI9881D_CMD(0x0f, 0x1d),
	ILI9881D_CMD(0x10, 0x1d),
	ILI9881D_CMD(0x11, 0x00),
	ILI9881D_CMD(0x12, 0x00),
	ILI9881D_CMD(0x13, 0x00),
	ILI9881D_CMD(0x14, 0x00),
	ILI9881D_CMD(0x15, 0x00),
	ILI9881D_CMD(0x16, 0x00),
	ILI9881D_CMD(0x17, 0x00),
	ILI9881D_CMD(0x18, 0x00),
	ILI9881D_CMD(0x19, 0x00),
	ILI9881D_CMD(0x1a, 0x00),
	ILI9881D_CMD(0x1b, 0x00),
	ILI9881D_CMD(0x1c, 0x00),
	ILI9881D_CMD(0x1d, 0x00),
	ILI9881D_CMD(0x1e, 0x40),
	ILI9881D_CMD(0x1f, 0x80),
	ILI9881D_CMD(0x20, 0x06),
	ILI9881D_CMD(0x21, 0x02),
	ILI9881D_CMD(0x22, 0x00),
	ILI9881D_CMD(0x23, 0x00),
	ILI9881D_CMD(0x24, 0x00),
	ILI9881D_CMD(0x25, 0x00),
	ILI9881D_CMD(0x26, 0x00),
	ILI9881D_CMD(0x27, 0x00),
	ILI9881D_CMD(0x28, 0x33),
	ILI9881D_CMD(0x29, 0x03),
	ILI9881D_CMD(0x2a, 0x00),
	ILI9881D_CMD(0x2b, 0x00),
	ILI9881D_CMD(0x2c, 0x00),
	ILI9881D_CMD(0x2d, 0x00),
	ILI9881D_CMD(0x2e, 0x00),
	ILI9881D_CMD(0x2f, 0x00),
	ILI9881D_CMD(0x30, 0x00),
	ILI9881D_CMD(0x31, 0x00),
	ILI9881D_CMD(0x32, 0x00),
	ILI9881D_CMD(0x33, 0x00),
	ILI9881D_CMD(0x34, 0x04),
	ILI9881D_CMD(0x35, 0x00),
	ILI9881D_CMD(0x36, 0x00),
	ILI9881D_CMD(0x37, 0x00),
	ILI9881D_CMD(0x38, 0x3c),
	ILI9881D_CMD(0x39, 0x35),
	ILI9881D_CMD(0x3a, 0x01),
	ILI9881D_CMD(0x3b, 0x40),
	ILI9881D_CMD(0x3c, 0x00),
	ILI9881D_CMD(0x3d, 0x01),
	ILI9881D_CMD(0x3e, 0x00),
	ILI9881D_CMD(0x3f, 0x00),
	ILI9881D_CMD(0x40, 0x00),
	ILI9881D_CMD(0x41, 0x88),
	ILI9881D_CMD(0x42, 0x00),
	ILI9881D_CMD(0x43, 0x00),
	ILI9881D_CMD(0x44, 0x1f),
	ILI9881D_CMD(0x50, 0x01),
	ILI9881D_CMD(0x51, 0x23),
	ILI9881D_CMD(0x52, 0x45),
	ILI9881D_CMD(0x53, 0x67),
	ILI9881D_CMD(0x54, 0x89),
	ILI9881D_CMD(0x55, 0xab),
	ILI9881D_CMD(0x56, 0x01),
	ILI9881D_CMD(0x57, 0x23),
	ILI9881D_CMD(0x58, 0x45),
	ILI9881D_CMD(0x59, 0x67),
	ILI9881D_CMD(0x5a, 0x89),
	ILI9881D_CMD(0x5b, 0xab),
	ILI9881D_CMD(0x5c, 0xcd),
	ILI9881D_CMD(0x5d, 0xef),
	ILI9881D_CMD(0x5e, 0x11),
	ILI9881D_CMD(0x5f, 0x01),
	ILI9881D_CMD(0x60, 0x00),
	ILI9881D_CMD(0x61, 0x15),
	ILI9881D_CMD(0x62, 0x14),
	ILI9881D_CMD(0x63, 0x0e),
	ILI9881D_CMD(0x64, 0x0f),
	ILI9881D_CMD(0x65, 0x0c),
	ILI9881D_CMD(0x66, 0x0d),
	ILI9881D_CMD(0x67, 0x06),
	ILI9881D_CMD(0x68, 0x02),
	ILI9881D_CMD(0x69, 0x07),
	ILI9881D_CMD(0x6a, 0x02),
	ILI9881D_CMD(0x6b, 0x02),
	ILI9881D_CMD(0x6c, 0x02),
	ILI9881D_CMD(0x6d, 0x02),
	ILI9881D_CMD(0x6e, 0x02),
	ILI9881D_CMD(0x6f, 0x02),
	ILI9881D_CMD(0x70, 0x02),
	ILI9881D_CMD(0x71, 0x02),
	ILI9881D_CMD(0x72, 0x02),
	ILI9881D_CMD(0x73, 0x02),
	ILI9881D_CMD(0x74, 0x02),
	ILI9881D_CMD(0x75, 0x01),
	ILI9881D_CMD(0x76, 0x00),
	ILI9881D_CMD(0x77, 0x14),
	ILI9881D_CMD(0x78, 0x15),
	ILI9881D_CMD(0x79, 0x0e),
	ILI9881D_CMD(0x7a, 0x0f),
	ILI9881D_CMD(0x7b, 0x0c),
	ILI9881D_CMD(0x7c, 0x0d),
	ILI9881D_CMD(0x7d, 0x06),
	ILI9881D_CMD(0x7e, 0x02),
	ILI9881D_CMD(0x7f, 0x07),
	ILI9881D_CMD(0x80, 0x02),
	ILI9881D_CMD(0x81, 0x02),
	ILI9881D_CMD(0x82, 0x02),
	ILI9881D_CMD(0x83, 0x02),
	ILI9881D_CMD(0x84, 0x02),
	ILI9881D_CMD(0x85, 0x02),
	ILI9881D_CMD(0x86, 0x02),
	ILI9881D_CMD(0x87, 0x02),
	ILI9881D_CMD(0x88, 0x02),
	ILI9881D_CMD(0x89, 0x02),
	ILI9881D_CMD(0x8a, 0x02),

	/* Page 4: power */
	ILI9881D_PAGE(4),
	ILI9881D_CMD(0x70, 0x00),
	ILI9881D_CMD(0x71, 0x00),
	ILI9881D_CMD(0x82, 0x0f),
	ILI9881D_CMD(0x84, 0x0f),
	ILI9881D_CMD(0x85, 0x0d),
	ILI9881D_CMD(0x32, 0xac),
	ILI9881D_CMD(0x8c, 0x80),
	ILI9881D_CMD(0x3c, 0xf5),
	ILI9881D_CMD(0xb5, 0x07),
	ILI9881D_CMD(0x31, 0x45),
	ILI9881D_CMD(0x3a, 0x24),
	ILI9881D_CMD(0x88, 0x33),

	/* Page 1: panel, VCOM, gamma */
	ILI9881D_PAGE(1),
	ILI9881D_CMD(0x22, 0x09),
	ILI9881D_CMD(0x31, 0x00),
	ILI9881D_CMD(0x53, 0x8a),
	ILI9881D_CMD(0x55, 0xa2),
	ILI9881D_CMD(0x50, 0x81),
	ILI9881D_CMD(0x51, 0x85),
	ILI9881D_CMD(0x62, 0x0d),
	ILI9881D_CMD(0xa0, 0x00),
	ILI9881D_CMD(0xa1, 0x1a),
	ILI9881D_CMD(0xa2, 0x28),
	ILI9881D_CMD(0xa3, 0x13),
	ILI9881D_CMD(0xa4, 0x16),
	ILI9881D_CMD(0xa5, 0x29),
	ILI9881D_CMD(0xa6, 0x1d),
	ILI9881D_CMD(0xa7, 0x1e),
	ILI9881D_CMD(0xa8, 0x84),
	ILI9881D_CMD(0xa9, 0x1c),
	ILI9881D_CMD(0xaa, 0x28),
	ILI9881D_CMD(0xab, 0x75),
	ILI9881D_CMD(0xac, 0x1a),
	ILI9881D_CMD(0xad, 0x19),
	ILI9881D_CMD(0xae, 0x4d),
	ILI9881D_CMD(0xaf, 0x22),
	ILI9881D_CMD(0xb0, 0x28),
	ILI9881D_CMD(0xb1, 0x54),
	ILI9881D_CMD(0xb2, 0x66),
	ILI9881D_CMD(0xb3, 0x39),
	ILI9881D_CMD(0xc0, 0x00),
	ILI9881D_CMD(0xc1, 0x1a),
	ILI9881D_CMD(0xc2, 0x28),
	ILI9881D_CMD(0xc3, 0x13),
	ILI9881D_CMD(0xc4, 0x16),
	ILI9881D_CMD(0xc5, 0x29),
	ILI9881D_CMD(0xc6, 0x1d),
	ILI9881D_CMD(0xc7, 0x1e),
	ILI9881D_CMD(0xc8, 0x84),
	ILI9881D_CMD(0xc9, 0x1c),
	ILI9881D_CMD(0xca, 0x28),
	ILI9881D_CMD(0xcb, 0x75),
	ILI9881D_CMD(0xcc, 0x1a),
	ILI9881D_CMD(0xcd, 0x19),
	ILI9881D_CMD(0xce, 0x4d),
	ILI9881D_CMD(0xcf, 0x22),
	ILI9881D_CMD(0xd0, 0x28),
	ILI9881D_CMD(0xd1, 0x54),
	ILI9881D_CMD(0xd2, 0x66),
	ILI9881D_CMD(0xd3, 0x39),
	/* Table ends on page 1; prepare() adds the 2-lane override, page 0 and TE. */
};

/*
 * Porches are the set verified on this panel with an ESP32-P4:
 *   HSA 20 / HBP 60 / HFP 60  (htotal 860)
 *   VSA 4  / VBP 20 / VFP 20  (vtotal 1324)
 * (all above the ILI9881D minimums VSA 2 / VBP 14 / VFP 8).
 *
 * The msm DSI host sets the lane rate straight from the pixel clock, with no
 * margin: lane_rate = pclk * bpp / lanes, DDR clock lane = lane_rate / 2.
 * The ILI9881D allows (datasheet Table 39, max per lane) and requires
 * (min 385 Mbps/lane):
 *      RGB565: 2 lanes <= 566 Mbps, 4 lanes <= 366 Mbps
 *      RGB888: 2 lanes <= 850 Mbps, 4 lanes <= 550 Mbps
 * so 4 lanes must use RGB888 and a pixel clock >= ~64.2 MHz.
 */

/* 4 lanes, RGB888, 60 Hz: 860 * 1324 * 60 = 68.318 MHz
 * lane rate = 68.318 * 24 / 4 = 410 Mbps, clock lane ~205 MHz */
static const struct drm_display_mode wks50095_mode = {
	.clock		= 68318,

	.hdisplay	= 720,
	.hsync_start	= 720 + 60,
	.hsync_end	= 720 + 60 + 20,
	.htotal		= 720 + 60 + 20 + 60,

	.vdisplay	= 1280,
	.vsync_start	= 1280 + 20,
	.vsync_end	= 1280 + 20 + 4,
	.vtotal		= 1280 + 20 + 4 + 20,

	.width_mm	= 62,
	.height_mm	= 110,

	.type		= DRM_MODE_TYPE_DRIVER | DRM_MODE_TYPE_PREFERRED,
};

/* 2 lanes, RGB565, 60 MHz (52.7 Hz): same pixel clock as the ESP32-P4 test.
 * lane rate = 60 * 16 / 2 = 480 Mbps, clock lane 240 MHz.
 * This setting flickers on the ESP32-P4 and on the Pi even with the backlight
 * held on constantly (so not backlight PWM). Raising it to 68.318 MHz (60 Hz,
 * 547 Mbps, Pi PLL gave 68.056 MHz / 544 Mbps) left the panel completely dark
 * on the loosely wired test rig, so it was reverted. ILI9881D Table 39 limit for
 * RGB565 2-lane is 566 Mbps. */
static const struct drm_display_mode wks50095_2lane_mode = {
	.clock		= 60000,

	.hdisplay	= 720,
	.hsync_start	= 720 + 60,
	.hsync_end	= 720 + 60 + 20,
	.htotal		= 720 + 60 + 20 + 60,

	.vdisplay	= 1280,
	.vsync_start	= 1280 + 20,
	.vsync_end	= 1280 + 20 + 4,
	.vtotal		= 1280 + 20 + 4 + 20,

	.width_mm	= 62,
	.height_mm	= 110,

	.type		= DRM_MODE_TYPE_DRIVER | DRM_MODE_TYPE_PREFERRED,
};

static const struct ili9881d_desc wks50095_desc = {
	.init		= wks50095_init,
	.init_len	= ARRAY_SIZE(wks50095_init),
	.mode		= &wks50095_mode,
	.lanes		= 4,
	.format		= MIPI_DSI_FMT_RGB888,
	.mode_flags	= MIPI_DSI_MODE_VIDEO | MIPI_DSI_MODE_VIDEO_SYNC_PULSE |
			  MIPI_DSI_MODE_LPM | MIPI_DSI_MODE_NO_EOT_PACKET,
};

static const struct ili9881d_desc wks50095_2lane_desc = {
	.init		= wks50095_init,
	.init_len	= ARRAY_SIZE(wks50095_init),
	.mode		= &wks50095_2lane_mode,
	.lanes		= 2,
	.format		= MIPI_DSI_FMT_RGB565,
	.mode_flags	= MIPI_DSI_MODE_VIDEO | MIPI_DSI_MODE_VIDEO_SYNC_PULSE |
			  MIPI_DSI_MODE_LPM | MIPI_DSI_MODE_NO_EOT_PACKET,
};

/*
 * 3 lanes, RGB888, same 68.318 MHz / 60 Hz timing as 4 lanes: lane rate
 * 68.318 * 24 / 3 = 547 Mbps (ILI9881D Table 39: 3 lanes RGB888 max 700 Mbps,
 * min 385). RGB565 would be 364 Mbps, below the minimum. Used to find which of
 * lanes 2/3 does not reach the panel.
 */
static const struct ili9881d_desc wks50095_3lane_desc = {
	.init		= wks50095_init,
	.init_len	= ARRAY_SIZE(wks50095_init),
	.mode		= &wks50095_mode,
	.lanes		= 3,
	.format		= MIPI_DSI_FMT_RGB888,
	.mode_flags	= MIPI_DSI_MODE_VIDEO | MIPI_DSI_MODE_VIDEO_SYNC_PULSE |
			  MIPI_DSI_MODE_LPM | MIPI_DSI_MODE_NO_EOT_PACKET,
};

/* ---------------------------------------------------------------------- */
/* Driver                                                                 */
/* ---------------------------------------------------------------------- */

static const char * const ili9881d_supply_names[] = {
	"vdd",		/* VDD pins 28-29, 3.3 V (IOVCC and VCI tied together on FPC) */
};

struct ili9881d {
	struct drm_panel panel;
	struct mipi_dsi_device *dsi;
	const struct ili9881d_desc *desc;

	struct regulator_bulk_data supplies[ARRAY_SIZE(ili9881d_supply_names)];
	struct gpio_desc *reset;
	struct gpio_desc *backlight;	/* optional LED driver enable */
	enum drm_panel_orientation orientation;
	bool prepared;			/* panel is initialised; protected by tune_lock */
};

static inline struct ili9881d *to_ili9881d(struct drm_panel *panel)
{
	return container_of(panel, struct ili9881d, panel);
}

static void ili9881d_switch_page(struct mipi_dsi_multi_context *dsi_ctx, u8 page)
{
	u8 buf[4] = { 0xff, 0x98, 0x81, page };

	mipi_dsi_dcs_write_buffer_multi(dsi_ctx, buf, sizeof(buf));
}

static void ili9881d_send_cmd(struct mipi_dsi_multi_context *dsi_ctx, u8 cmd, u8 data)
{
	u8 buf[2] = { cmd, data };

	mipi_dsi_dcs_write_buffer_multi(dsi_ctx, buf, sizeof(buf));
}

/*
 * DSI mode flags for the video stream, read once at probe (needs a reload or reboot).
 * -1 uses the table value. Bits: VIDEO 0x1, VIDEO_BURST 0x2, VIDEO_SYNC_PULSE 0x4,
 * VIDEO_HSE 0x10, NO_EOT_PACKET 0x200, CLOCK_NON_CONTINUOUS 0x400, LPM 0x800.
 * The panels the Pi itself supports on this host use 0x801 (sync events, EoTp on).
 */
static int dsi_flags = -1;
module_param(dsi_flags, int, 0444);
MODULE_PARM_DESC(dsi_flags, "DSI mode flags override, e.g. 0x801 (-1 = default of the selected panel entry)");

/* ---------------------------------------------------------------------- */
/* Live tuning: VCOM, inversion and the built-in test patterns             */
/* ---------------------------------------------------------------------- */

/* Vendor values in the init table (Page 1): VCM1 for GS_PANEL=0, VCM2 for GS_PANEL=1. */
#define ILI9881D_VCM1_VENDOR	0x8a
#define ILI9881D_VCM2_VENDOR	0xa2

static DEFINE_MUTEX(tune_lock);
static struct ili9881d *tune_ctx;	/* the (single) bound panel, for the parameter setters */

static int vcom_offset;		/* 12.5 mV steps; larger = more negative VCOM */
static int inversion = -1;	/* Page 1 R31h DINV[3:0]; -1 keeps the vendor value 0 (column) */
static int bist;		/* 0 off, 1 cycle the basic patterns, 2 "1 Dot Flicker" */
static int bist_gray = 0x80;	/* gray level of the 1 Dot Flicker pattern (Page 4 R30h) */

/*
 * Write the tuning parameters to the panel. Uses the same LP command path as the
 * init sequence. Called at the end of prepare() and, while the panel is up, every
 * time a parameter below is changed through /sys/module/<name>/parameters/.
 */
static int ili9881d_apply_tuning(struct ili9881d *ctx)
{
	struct mipi_dsi_multi_context dsi_ctx = { .dsi = ctx->dsi };
	int vcm1 = clamp(ILI9881D_VCM1_VENDOR + vcom_offset, 0, 0xff);
	int vcm2 = clamp(ILI9881D_VCM2_VENDOR + vcom_offset, 0, 0xff);

	ili9881d_switch_page(&dsi_ctx, 1);
	ili9881d_send_cmd(&dsi_ctx, 0x53, vcm1);
	ili9881d_send_cmd(&dsi_ctx, 0x55, vcm2);
	ili9881d_send_cmd(&dsi_ctx, 0x31, inversion >= 0 ? inversion & 0x0f : 0x00);

	ili9881d_switch_page(&dsi_ctx, 4);
	switch (bist) {
	case 1:		/* white, black, red, green, blue, gray, color bar; 64 frames each */
		ili9881d_send_cmd(&dsi_ctx, 0x2c, 0xff);
		ili9881d_send_cmd(&dsi_ctx, 0x2d, 0x00);
		ili9881d_send_cmd(&dsi_ctx, 0x2e, 0x00);
		ili9881d_send_cmd(&dsi_ctx, 0x2f, 0x01);
		break;
	case 2:		/* FRM_PT[17] only: the pattern meant for VCOM tuning */
		ili9881d_send_cmd(&dsi_ctx, 0x2c, 0x00);
		ili9881d_send_cmd(&dsi_ctx, 0x2d, 0x00);
		ili9881d_send_cmd(&dsi_ctx, 0x2e, 0x80);
		ili9881d_send_cmd(&dsi_ctx, 0x30, bist_gray & 0xff);
		ili9881d_send_cmd(&dsi_ctx, 0x2f, 0x01);
		break;
	default:	/* FRM_EN=0, back to the video stream */
		ili9881d_send_cmd(&dsi_ctx, 0x2f, 0x00);
		break;
	}
	ili9881d_switch_page(&dsi_ctx, 0);

	if (dsi_ctx.accum_err)
		dev_err(&ctx->dsi->dev, "tuning write failed: %d\n", dsi_ctx.accum_err);
	else
		dev_info(&ctx->dsi->dev,
			 "tuning: vcom_offset=%d (VCM1=0x%02x VCM2=0x%02x) inversion=%d bist=%d bist_gray=0x%02x\n",
			 vcom_offset, vcm1, vcm2, inversion, bist, bist_gray & 0xff);

	return dsi_ctx.accum_err;
}

static int ili9881d_tune_set(const char *val, const struct kernel_param *kp)
{
	int ret = param_set_int(val, kp);

	if (ret)
		return ret;

	mutex_lock(&tune_lock);
	if (tune_ctx && tune_ctx->prepared)
		ret = ili9881d_apply_tuning(tune_ctx);
	mutex_unlock(&tune_lock);

	return ret;
}

static const struct kernel_param_ops ili9881d_tune_ops = {
	.set = ili9881d_tune_set,
	.get = param_get_int,
};

module_param_cb(vcom_offset, &ili9881d_tune_ops, &vcom_offset, 0644);
MODULE_PARM_DESC(vcom_offset, "VCOM shift in 12.5 mV steps added to the vendor VCM1/VCM2 (Page 1 R53h/R55h), applied live");
module_param_cb(inversion, &ili9881d_tune_ops, &inversion, 0644);
MODULE_PARM_DESC(inversion, "Page 1 R31h DINV[3:0]: 0 column, 1 1-dot, 2 2-dot ... (-1 = vendor), applied live");
module_param_cb(bist, &ili9881d_tune_ops, &bist, 0644);
MODULE_PARM_DESC(bist, "Built-in test pattern: 0 off, 1 cycle basic patterns, 2 1 Dot Flicker, applied live");
module_param_cb(bist_gray, &ili9881d_tune_ops, &bist_gray, 0644);
MODULE_PARM_DESC(bist_gray, "Gray level (0-255) of the 1 Dot Flicker pattern (Page 4 R30h), applied live");

static void ili9881d_power_off(struct ili9881d *ctx)
{
	gpiod_set_value_cansleep(ctx->backlight, 0);
	gpiod_set_value_cansleep(ctx->reset, 1);
	regulator_bulk_disable(ARRAY_SIZE(ctx->supplies), ctx->supplies);
}

static int ili9881d_prepare(struct drm_panel *panel)
{
	struct ili9881d *ctx = to_ili9881d(panel);
	struct mipi_dsi_multi_context dsi_ctx = { .dsi = ctx->dsi };
	size_t i;
	int ret;

	/* Spec: reset low >= 10 us, wait >= 5 ms before commands, 120 ms before sleep-out. */
	ret = regulator_bulk_enable(ARRAY_SIZE(ctx->supplies), ctx->supplies);
	if (ret)
		return ret;
	usleep_range(5000, 10000);

	gpiod_set_value_cansleep(ctx->reset, 0);
	usleep_range(1000, 2000);
	gpiod_set_value_cansleep(ctx->reset, 1);
	usleep_range(10000, 20000);
	gpiod_set_value_cansleep(ctx->reset, 0);
	msleep(120);

	/*
	 * Without a wired RESET pin (and with VDD always on) the panel keeps
	 * whatever state it had across a warm reboot or a modeset, for example
	 * a BIST pattern left enabled. Reset it in software: SWRESET restores all
	 * registers to defaults; wait 5 ms, or 120 ms if it was in Sleep Out.
	 */
	if (!ctx->reset) {
		mipi_dsi_dcs_soft_reset_multi(&dsi_ctx);
		mipi_dsi_msleep(&dsi_ctx, 120);
	}

	for (i = 0; i < ctx->desc->init_len; i++) {
		const struct ili9881d_instr *in = &ctx->desc->init[i];

		if (in->op == ILI9881D_SWITCH_PAGE)
			ili9881d_switch_page(&dsi_ctx, in->data);
		else
			ili9881d_send_cmd(&dsi_ctx, in->cmd, in->data);
	}

	/*
	 * Override the module's LANSEL strap in software (Page 1 R(B7h):
	 * LANSEL_SW_EN=1, LANSEL_SW=1 -> 2 lanes, LANSEL_SW=0 -> 3 or 4 lanes). The
	 * strap is fixed on the module and not documented. 2 lanes is the same
	 * override the ESP32-P4 test used; 4 lanes is the value Espressif's
	 * esp_lcd_ili9881c uses (ILI9881C_DSI_3_4_LANE). Added for 4 lanes because the
	 * panel showed the BIST pattern but no video with a 4-lane host stream on the Pi.
	 */
	ili9881d_switch_page(&dsi_ctx, 1);
	ili9881d_send_cmd(&dsi_ctx, 0xb7, ctx->desc->lanes == 2 ? 0x03 : 0x02);

	/*
	 * 3 lanes also need Page 4 R(00h) MIPI_LANE_SEL (bit 7) cleared: its default
	 * 0x80 selects 4 lanes, 0 selects 3 (datasheet Table 2, pads D0, D1, CLK, D2).
	 */
	if (ctx->desc->lanes == 3) {
		ili9881d_switch_page(&dsi_ctx, 4);
		ili9881d_send_cmd(&dsi_ctx, 0x00, 0x00);
	}

	ili9881d_switch_page(&dsi_ctx, 0);
	ili9881d_send_cmd(&dsi_ctx, 0x35, 0x00);	/* TE on, as in the vendor sequence */

	mipi_dsi_dcs_exit_sleep_mode_multi(&dsi_ctx);
	mipi_dsi_msleep(&dsi_ctx, 120);
	mipi_dsi_dcs_set_display_on_multi(&dsi_ctx);
	mipi_dsi_msleep(&dsi_ctx, 20);

	if (dsi_ctx.accum_err) {
		dev_err(&ctx->dsi->dev, "init sequence failed: %d\n", dsi_ctx.accum_err);
		ili9881d_power_off(ctx);
		return dsi_ctx.accum_err;
	}

	/* VCOM / inversion / BIST from the module parameters (also turns BIST off if it was left on). */
	mutex_lock(&tune_lock);
	ret = ili9881d_apply_tuning(ctx);
	ctx->prepared = !ret;
	mutex_unlock(&tune_lock);
	if (ret) {
		ili9881d_power_off(ctx);
		return ret;
	}

	return 0;
}

static int ili9881d_unprepare(struct drm_panel *panel)
{
	struct ili9881d *ctx = to_ili9881d(panel);
	struct mipi_dsi_multi_context dsi_ctx = { .dsi = ctx->dsi };

	mutex_lock(&tune_lock);
	ctx->prepared = false;
	mutex_unlock(&tune_lock);

	mipi_dsi_dcs_set_display_off_multi(&dsi_ctx);
	mipi_dsi_dcs_enter_sleep_mode_multi(&dsi_ctx);
	mipi_dsi_msleep(&dsi_ctx, 120);

	ili9881d_power_off(ctx);

	return 0;
}

/*
 * The kernel has no gpio-backlight driver (CONFIG_BACKLIGHT_GPIO is off), so the
 * LED driver enable is switched here: on once video is running, off first when
 * the pipeline shuts down. This avoids a white flash while the panel starts up.
 */
static int ili9881d_enable(struct drm_panel *panel)
{
	gpiod_set_value_cansleep(to_ili9881d(panel)->backlight, 1);

	return 0;
}

static int ili9881d_disable(struct drm_panel *panel)
{
	gpiod_set_value_cansleep(to_ili9881d(panel)->backlight, 0);

	return 0;
}

static int ili9881d_get_modes(struct drm_panel *panel, struct drm_connector *connector)
{
	struct ili9881d *ctx = to_ili9881d(panel);

	return drm_connector_helper_get_modes_fixed(connector, ctx->desc->mode);
}

static enum drm_panel_orientation ili9881d_get_orientation(struct drm_panel *panel)
{
	return to_ili9881d(panel)->orientation;
}

static const struct drm_panel_funcs ili9881d_funcs = {
	.prepare		= ili9881d_prepare,
	.enable			= ili9881d_enable,
	.disable		= ili9881d_disable,
	.unprepare		= ili9881d_unprepare,
	.get_modes		= ili9881d_get_modes,
	.get_orientation	= ili9881d_get_orientation,
};

static int ili9881d_probe(struct mipi_dsi_device *dsi)
{
	struct device *dev = &dsi->dev;
	struct ili9881d *ctx;
	size_t i;
	int ret;

	ctx = devm_drm_panel_alloc(dev, struct ili9881d, panel,
				   &ili9881d_funcs, DRM_MODE_CONNECTOR_DSI);
	if (IS_ERR(ctx))
		return PTR_ERR(ctx);

	ctx->dsi = dsi;
	ctx->desc = of_device_get_match_data(dev);
	if (!ctx->desc)
		return -ENODEV;
	mipi_dsi_set_drvdata(dsi, ctx);

	for (i = 0; i < ARRAY_SIZE(ctx->supplies); i++)
		ctx->supplies[i].supply = ili9881d_supply_names[i];
	ret = devm_regulator_bulk_get(dev, ARRAY_SIZE(ctx->supplies), ctx->supplies);
	if (ret)
		return dev_err_probe(dev, ret, "failed to get regulators\n");

	/*
	 * reset-gpios is optional (the board pulls RESET high) and active-low
	 * in DT; "1" means reset asserted.
	 */
	ctx->reset = devm_gpiod_get_optional(dev, "reset", GPIOD_OUT_HIGH);
	if (IS_ERR(ctx->reset))
		return dev_err_probe(dev, PTR_ERR(ctx->reset), "failed to get reset gpio\n");

	/* Optional backlight-gpios: enable of the LED boost driver, active high. */
	ctx->backlight = devm_gpiod_get_optional(dev, "backlight", GPIOD_OUT_LOW);
	if (IS_ERR(ctx->backlight))
		return dev_err_probe(dev, PTR_ERR(ctx->backlight), "failed to get backlight gpio\n");

	ret = of_drm_get_panel_orientation(dev->of_node, &ctx->orientation);
	if (ret)
		return dev_err_probe(dev, ret, "failed to get orientation\n");

	/* Optional "backlight = <&...>" phandle in DT. */
	ret = drm_panel_of_backlight(&ctx->panel);
	if (ret)
		return dev_err_probe(dev, ret, "failed to get backlight\n");

	/* Let the MSM DSI host power up before panel prepare sends commands. */
	ctx->panel.prepare_prev_first = true;

	drm_panel_add(&ctx->panel);

	dsi->lanes = ctx->desc->lanes;
	dsi->format = ctx->desc->format;
	dsi->mode_flags = dsi_flags >= 0 ? dsi_flags : ctx->desc->mode_flags;

	ret = mipi_dsi_attach(dsi);
	if (ret) {
		drm_panel_remove(&ctx->panel);
		return dev_err_probe(dev, ret, "failed to attach to DSI host\n");
	}

	mutex_lock(&tune_lock);
	tune_ctx = ctx;
	mutex_unlock(&tune_lock);

	return 0;
}

static void ili9881d_remove(struct mipi_dsi_device *dsi)
{
	struct ili9881d *ctx = mipi_dsi_get_drvdata(dsi);
	int ret;

	mutex_lock(&tune_lock);
	tune_ctx = NULL;
	mutex_unlock(&tune_lock);

	ret = mipi_dsi_detach(dsi);
	if (ret < 0)
		dev_err(&dsi->dev, "failed to detach from DSI host: %d\n", ret);

	drm_panel_remove(&ctx->panel);
}

static const struct of_device_id ili9881d_of_match[] = {
	/* Rename "mycompany" to your own vendor prefix. */
	{ .compatible = "mycompany,wks50095", .data = &wks50095_desc },
	{ .compatible = "mycompany,wks50095-2lane", .data = &wks50095_2lane_desc },
	{ .compatible = "mycompany,wks50095-3lane", .data = &wks50095_3lane_desc },
	{ /* sentinel */ }
};
MODULE_DEVICE_TABLE(of, ili9881d_of_match);

static struct mipi_dsi_driver ili9881d_driver = {
	.probe	= ili9881d_probe,
	.remove	= ili9881d_remove,
	.driver	= {
		.name		= "panel-ilitek-ili9881d",
		.of_match_table	= ili9881d_of_match,
	},
};
module_mipi_dsi_driver(ili9881d_driver);

MODULE_DESCRIPTION("Ilitek ILI9881D MIPI-DSI panel driver (UNO Q add-on example)");
MODULE_LICENSE("GPL");
