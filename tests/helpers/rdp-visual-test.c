/*
 * Headless FreeRDP 3 visual & dynamic-resize regression test client.
 *
 * Connects to a KRdp server (TLS + AutoLogon / PAM mode), inspects the
 * rendered BGRA32 framebuffer in rdpGdi for the 4-quadrant color switcher
 * (tests/helpers/quadrant-test.qml), verifies both Palette A and Palette B
 * are painted, sends an RDPEDISP DisplayControl resize PDU, and verifies
 * that the framebuffer resizes and continues alternating both palettes.
 *
 * Build:
 *   gcc -O2 -Wall -Wextra -o rdp-visual-test rdp-visual-test.c \
 *       $(pkg-config --cflags --libs freerdp3 freerdp-client3 winpr3)
 *
 * Usage:
 *   rdp-visual-test --host <ip> --port <port> --user <user> --password <pass> \
 *       [--initial-w 1280] [--initial-h 720] [--resize-w 1600] [--resize-h 900] \
 *       [--timeout 30] [--dump-dir /tmp/shots]
 */

#include <errno.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wdeprecated-declarations"
#endif
#include <freerdp/addin.h>
#include <freerdp/channels/channels.h>
#include <freerdp/client.h>
#include <freerdp/client/channels.h>
#include <freerdp/client/cmdline.h>
#include <freerdp/client/disp.h>
#include <freerdp/client/rdpgfx.h>
#include <freerdp/freerdp.h>
#include <freerdp/gdi/gdi.h>
#include <freerdp/gdi/gfx.h>
#include <winpr/synch.h>
#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic pop
#endif

typedef struct {
    int r, g, b;
} Rgb;

/* Must match tests/helpers/quadrant-test.qml */
static const Rgb PALETTE_A[4] = {
    {230, 32, 32},   /* Top-Left: Red      #E62020 */
    {32, 200, 32},   /* Top-Right: Green   #20C820 */
    {32, 64, 230},   /* Bottom-Left: Blue  #2040E6 */
    {230, 216, 32},  /* Bottom-Right: Ylw  #E6D820 */
};

static const Rgb PALETTE_B[4] = {
    {32, 216, 230},  /* Top-Left: Cyan     #20D8E6 */
    {220, 32, 220},  /* Top-Right: Magenta #DC20DC */
    {235, 136, 32},  /* Bottom-Left: Orng  #EB8820 */
    {236, 236, 236}, /* Bottom-Right: Wht  #ECECEC */
};

#define COLOR_TOLERANCE 45

typedef enum {
    STAGE_INITIAL_CAPTURE = 0,
    STAGE_WAIT_RESIZE = 1,
    STAGE_RESIZED_CAPTURE = 2,
    STAGE_DONE = 3,
} TestStage;

typedef struct {
    rdpClientContext client;
    RdpgfxClientContext *gfx;
    DispClientContext *disp;
    bool disp_ready;

    uint32_t initial_w;
    uint32_t initial_h;
    uint32_t resize_w;
    uint32_t resize_h;
    int timeout_sec;
    const char *dump_dir;
    bool probe_h264;
    pcRdpgfxSurfaceCommand orig_surface_command;
    uint32_t avc_frames;
    uint64_t avc_bytes;

    TestStage stage;
    bool seen_initial_a;
    bool seen_initial_b;
    bool resize_sent;
    bool resized_observed;
    bool seen_resized_a;
    bool seen_resized_b;
} VisualTestContext;

static double now_sec(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static void dump_ppm(const rdpGdi *gdi, const char *dir, const char *name)
{
    if (!dir || !gdi || !gdi->primary_buffer || gdi->width <= 0 || gdi->height <= 0)
        return;

    char path[512];
    snprintf(path, sizeof(path), "%s/%s.ppm", dir, name);
    FILE *fp = fopen(path, "wb");
    if (!fp)
        return;

    fprintf(fp, "P6\n%d %d\n255\n", gdi->width, gdi->height);
    for (int y = 0; y < gdi->height; y++) {
        const uint8_t *row = gdi->primary_buffer + (size_t)y * gdi->stride;
        for (int x = 0; x < gdi->width; x++) {
            uint8_t b = row[x * 4 + 0];
            uint8_t g = row[x * 4 + 1];
            uint8_t r = row[x * 4 + 2];
            uint8_t rgb[3] = {r, g, b};
            fwrite(rgb, 1, 3, fp);
        }
    }
    fclose(fp);
}

static Rgb sample_patch(const rdpGdi *gdi, int cx, int cy)
{
    const int half = 8;
    int x0 = cx - half < 0 ? 0 : cx - half;
    int y0 = cy - half < 0 ? 0 : cy - half;
    int x1 = cx + half >= gdi->width ? gdi->width - 1 : cx + half;
    int y1 = cy + half >= gdi->height ? gdi->height - 1 : cy + half;

    long sr = 0, sg = 0, sb = 0, count = 0;
    for (int y = y0; y <= y1; y++) {
        const uint8_t *row = gdi->primary_buffer + (size_t)y * gdi->stride;
        for (int x = x0; x <= x1; x++) {
            sb += row[x * 4 + 0];
            sg += row[x * 4 + 1];
            sr += row[x * 4 + 2];
            count++;
        }
    }

    Rgb out = {0, 0, 0};
    if (count > 0) {
        out.r = (int)(sr / count);
        out.g = (int)(sg / count);
        out.b = (int)(sb / count);
    }
    return out;
}

static bool rgb_matches(Rgb a, Rgb b)
{
    return abs(a.r - b.r) <= COLOR_TOLERANCE &&
           abs(a.g - b.g) <= COLOR_TOLERANCE &&
           abs(a.b - b.b) <= COLOR_TOLERANCE;
}

static bool matches_palette(const rdpGdi *gdi, const Rgb pal[4])
{
    if (!gdi || !gdi->primary_buffer || gdi->width < 64 || gdi->height < 64)
        return false;

    const int pts[4][2] = {
        {gdi->width / 4, gdi->height / 4},
        {(gdi->width * 3) / 4, gdi->height / 4},
        {gdi->width / 4, (gdi->height * 3) / 4},
        {(gdi->width * 3) / 4, (gdi->height * 3) / 4},
    };

    for (int i = 0; i < 4; i++) {
        Rgb s = sample_patch(gdi, pts[i][0], pts[i][1]);
        if (!rgb_matches(s, pal[i]))
            return false;
    }
    return true;
}

static void inspect_framebuffer(VisualTestContext *vctx)
{
    rdpGdi *gdi = vctx->client.context.gdi;
    if (!gdi || !gdi->primary_buffer)
        return;

    bool is_a = matches_palette(gdi, PALETTE_A);
    bool is_b = matches_palette(gdi, PALETTE_B);

    if (vctx->stage == STAGE_INITIAL_CAPTURE) {
        if (is_a && !vctx->seen_initial_a) {
            vctx->seen_initial_a = true;
            printf("[rdp-visual] Observed initial Palette A at %dx%d\n", gdi->width, gdi->height);
            fflush(stdout);
            dump_ppm(gdi, vctx->dump_dir, "initial-palette-a");
        }
        if (is_b && !vctx->seen_initial_b) {
            vctx->seen_initial_b = true;
            printf("[rdp-visual] Observed initial Palette B at %dx%d\n", gdi->width, gdi->height);
            fflush(stdout);
            dump_ppm(gdi, vctx->dump_dir, "initial-palette-b");
        }
        if (vctx->seen_initial_a && vctx->seen_initial_b) {
            vctx->stage = STAGE_WAIT_RESIZE;
        }
    } else if (vctx->stage == STAGE_RESIZED_CAPTURE) {
        if ((uint32_t)gdi->width != vctx->resize_w || (uint32_t)gdi->height != vctx->resize_h)
            return;

        if (is_a && !vctx->seen_resized_a) {
            vctx->seen_resized_a = true;
            printf("[rdp-visual] Observed resized Palette A at %dx%d\n", gdi->width, gdi->height);
            fflush(stdout);
            dump_ppm(gdi, vctx->dump_dir, "resized-palette-a");
        }
        if (is_b && !vctx->seen_resized_b) {
            vctx->seen_resized_b = true;
            printf("[rdp-visual] Observed resized Palette B at %dx%d\n", gdi->width, gdi->height);
            fflush(stdout);
            dump_ppm(gdi, vctx->dump_dir, "resized-palette-b");
        }
        if (vctx->seen_resized_a && vctx->seen_resized_b) {
            vctx->stage = STAGE_DONE;
        }
    }
}

static UINT on_disp_caps(DispClientContext *disp, UINT32 maxNumMonitors, UINT32 maxMonitorAreaFactorA,
                         UINT32 maxMonitorAreaFactorB)
{
    (void)maxNumMonitors;
    (void)maxMonitorAreaFactorA;
    (void)maxMonitorAreaFactorB;
    VisualTestContext *vctx = (VisualTestContext *)disp->custom;
    if (vctx) {
        vctx->disp_ready = true;
        printf("[rdp-visual] DisplayControl channel ready\n");
        fflush(stdout);
    }
    return CHANNEL_RC_OK;
}

static UINT on_surface_command(RdpgfxClientContext *context, const RDPGFX_SURFACE_COMMAND *cmd)
{
    rdpGdi *gdi = context ? (rdpGdi *)context->custom : NULL;
    VisualTestContext *vctx = gdi ? (VisualTestContext *)gdi->context : NULL;

    if (vctx && cmd && cmd->length > 0 &&
        (cmd->codecId == RDPGFX_CODECID_AVC420 ||
         cmd->codecId == RDPGFX_CODECID_AVC444 ||
         cmd->codecId == RDPGFX_CODECID_AVC444v2)) {
        vctx->avc_frames++;
        vctx->avc_bytes += cmd->length;
        if (vctx->avc_frames == 1) {
            printf("[rdp-visual] Received first H.264/AVC GFX frame (codec=0x%04x, %u bytes, %ux%u)\n",
                   cmd->codecId, cmd->length, cmd->width, cmd->height);
            fflush(stdout);
        }
    }

    if (vctx && vctx->orig_surface_command) {
        UINT rc = vctx->orig_surface_command(context, cmd);
        /* Hosts with Fedora's noopenh264 stub cannot decode H.264 client-side;
         * in --probe-h264 mode we still verify real encoded AVC frames on the wire. */
        if (vctx->probe_h264) {
            return CHANNEL_RC_OK;
        }
        return rc;
    }
    return CHANNEL_RC_OK;
}

static void on_channel_connected(void *context, const ChannelConnectedEventArgs *e)
{
    VisualTestContext *vctx = (VisualTestContext *)context;
    if (!vctx || !e)
        return;

    printf("[rdp-visual] Channel connected: %s\n", e->name ? e->name : "(null)");
    fflush(stdout);

    if (strcmp(e->name, RDPGFX_DVC_CHANNEL_NAME) == 0) {
        vctx->gfx = (RdpgfxClientContext *)e->pInterface;
        if (vctx->client.context.gdi && vctx->gfx) {
            gdi_graphics_pipeline_init(vctx->client.context.gdi, vctx->gfx);
            vctx->orig_surface_command = vctx->gfx->SurfaceCommand;
            vctx->gfx->SurfaceCommand = on_surface_command;
        }
    } else if (strcmp(e->name, DISP_DVC_CHANNEL_NAME) == 0) {
        vctx->disp = (DispClientContext *)e->pInterface;
        vctx->disp->custom = vctx;
        vctx->disp->DisplayControlCaps = on_disp_caps;
        vctx->disp_ready = true;
    }
}

static void on_channel_disconnected(void *context, const ChannelDisconnectedEventArgs *e)
{
    VisualTestContext *vctx = (VisualTestContext *)context;
    if (!vctx || !e)
        return;

    if (strcmp(e->name, RDPGFX_DVC_CHANNEL_NAME) == 0) {
        if (vctx->client.context.gdi && vctx->gfx) {
            gdi_graphics_pipeline_uninit(vctx->client.context.gdi, vctx->gfx);
        }
        vctx->gfx = NULL;
    } else if (strcmp(e->name, DISP_DVC_CHANNEL_NAME) == 0) {
        vctx->disp = NULL;
        vctx->disp_ready = false;
    }
}

static BOOL on_desktop_resize(rdpContext *context)
{
    VisualTestContext *vctx = (VisualTestContext *)context;
    rdpSettings *settings = context->settings;
    uint32_t w = freerdp_settings_get_uint32(settings, FreeRDP_DesktopWidth);
    uint32_t h = freerdp_settings_get_uint32(settings, FreeRDP_DesktopHeight);

    printf("[rdp-visual] DesktopResize event: %ux%u\n", w, h);
    fflush(stdout);

    if (!gdi_resize(context->gdi, w, h))
        return FALSE;

    if (vctx->resize_sent && w == vctx->resize_w && h == vctx->resize_h) {
        vctx->resized_observed = true;
        vctx->stage = STAGE_RESIZED_CAPTURE;
    }
    return TRUE;
}

static BOOL on_end_paint(rdpContext *context)
{
    VisualTestContext *vctx = (VisualTestContext *)context;
    inspect_framebuffer(vctx);
    return TRUE;
}

static BOOL on_pre_connect(freerdp *instance)
{
    rdpContext *context = instance->context;
    VisualTestContext *vctx = (VisualTestContext *)context;
    rdpSettings *settings = context->settings;

    freerdp_settings_set_bool(settings, FreeRDP_SoftwareGdi, TRUE);
    freerdp_settings_set_bool(settings, FreeRDP_SupportGraphicsPipeline, TRUE);
    if (vctx->probe_h264) {
        /* Advertise H.264/AVC420 so KRdp initializes its H.264 hardware encoder (e.g. h264_vulkan) */
        freerdp_settings_set_bool(settings, FreeRDP_GfxH264, TRUE);
        freerdp_settings_set_bool(settings, FreeRDP_GfxAVC444, FALSE);
        freerdp_settings_set_bool(settings, FreeRDP_GfxAVC444v2, FALSE);
        freerdp_settings_set_bool(settings, FreeRDP_GfxProgressive, FALSE);
    } else {
        /* Force progressive GFX (avoid OpenH264 dependency on hosts with noopenh264 stub) */
        freerdp_settings_set_bool(settings, FreeRDP_GfxH264, FALSE);
        freerdp_settings_set_bool(settings, FreeRDP_GfxAVC444, FALSE);
        freerdp_settings_set_bool(settings, FreeRDP_GfxAVC444v2, FALSE);
        freerdp_settings_set_bool(settings, FreeRDP_GfxProgressive, TRUE);
    }
    freerdp_settings_set_bool(settings, FreeRDP_SupportDynamicChannels, TRUE);
    freerdp_settings_set_bool(settings, FreeRDP_SupportDisplayControl, TRUE);

    const char *rdpgfx_args[] = {"rdpgfx"};
    const char *disp_args[] = {"disp"};
    freerdp_client_add_dynamic_channel(settings, 1, rdpgfx_args);
    freerdp_client_add_dynamic_channel(settings, 1, disp_args);

    PubSub_SubscribeChannelConnected(context->pubSub, on_channel_connected);
    PubSub_SubscribeChannelDisconnected(context->pubSub, on_channel_disconnected);

    return freerdp_client_load_addins(context->channels, settings);
}

static BOOL on_post_connect(freerdp *instance)
{
    rdpContext *context = instance->context;
    if (!gdi_init(instance, PIXEL_FORMAT_BGRA32))
        return FALSE;

    context->update->DesktopResize = on_desktop_resize;
    context->update->EndPaint = on_end_paint;
    return TRUE;
}

static void on_post_disconnect(freerdp *instance)
{
    if (instance && instance->context) {
        gdi_free(instance);
    }
}

static bool send_resize(VisualTestContext *vctx)
{
    if (!vctx->disp || !vctx->disp->SendMonitorLayout || !vctx->disp_ready)
        return false;

    DISPLAY_CONTROL_MONITOR_LAYOUT layout;
    memset(&layout, 0, sizeof(layout));
    layout.Flags = DISPLAY_CONTROL_MONITOR_PRIMARY;
    layout.Left = 0;
    layout.Top = 0;
    layout.Width = vctx->resize_w;
    layout.Height = vctx->resize_h;
    layout.Orientation = ORIENTATION_LANDSCAPE;
    layout.DesktopScaleFactor = 100;
    layout.DeviceScaleFactor = 100;

    printf("[rdp-visual] Sending DisplayControl resize PDU: %ux%u\n", vctx->resize_w, vctx->resize_h);
    fflush(stdout);

    UINT rc = vctx->disp->SendMonitorLayout(vctx->disp, 1, &layout);
    if (rc != CHANNEL_RC_OK) {
        fprintf(stderr, "[rdp-visual] SendMonitorLayout failed: 0x%x\n", rc);
        return false;
    }
    vctx->resize_sent = true;
    return true;
}

static BOOL on_client_new(freerdp *instance, rdpContext *context)
{
    (void)context;
    instance->PreConnect = on_pre_connect;
    instance->PostConnect = on_post_connect;
    instance->PostDisconnect = on_post_disconnect;
    return TRUE;
}

static void on_client_free(freerdp *instance, rdpContext *context)
{
    (void)instance;
    (void)context;
}

int main(int argc, char **argv)
{
    const char *host = NULL;
    uint32_t port = 3389;
    const char *user = NULL;
    const char *password = NULL;
    uint32_t initial_w = 1280;
    uint32_t initial_h = 720;
    uint32_t resize_w = 1600;
    uint32_t resize_h = 900;
    int timeout_sec = 30;
    const char *dump_dir = NULL;
    bool probe_h264 = false;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--host") == 0 && i + 1 < argc) {
            host = argv[++i];
        } else if (strcmp(argv[i], "--port") == 0 && i + 1 < argc) {
            port = (uint32_t)atoi(argv[++i]);
        } else if (strcmp(argv[i], "--user") == 0 && i + 1 < argc) {
            user = argv[++i];
        } else if (strcmp(argv[i], "--password") == 0 && i + 1 < argc) {
            password = argv[++i];
        } else if (strcmp(argv[i], "--initial-w") == 0 && i + 1 < argc) {
            initial_w = (uint32_t)atoi(argv[++i]);
        } else if (strcmp(argv[i], "--initial-h") == 0 && i + 1 < argc) {
            initial_h = (uint32_t)atoi(argv[++i]);
        } else if (strcmp(argv[i], "--resize-w") == 0 && i + 1 < argc) {
            resize_w = (uint32_t)atoi(argv[++i]);
        } else if (strcmp(argv[i], "--resize-h") == 0 && i + 1 < argc) {
            resize_h = (uint32_t)atoi(argv[++i]);
        } else if (strcmp(argv[i], "--timeout") == 0 && i + 1 < argc) {
            timeout_sec = atoi(argv[++i]);
        } else if (strcmp(argv[i], "--dump-dir") == 0 && i + 1 < argc) {
            dump_dir = argv[++i];
        } else if (strcmp(argv[i], "--probe-h264") == 0) {
            probe_h264 = true;
        } else {
            fprintf(stderr, "Unknown or incomplete argument: %s\n", argv[i]);
            return 2;
        }
    }

    if (!host || !user || !password) {
        fprintf(stderr, "Usage: %s --host <ip> --port <port> --user <user> --password <pass>\n", argv[0]);
        return 2;
    }

    RDP_CLIENT_ENTRY_POINTS entryPoints;
    memset(&entryPoints, 0, sizeof(entryPoints));
    entryPoints.Size = sizeof(RDP_CLIENT_ENTRY_POINTS);
    entryPoints.Version = RDP_CLIENT_INTERFACE_VERSION;
    entryPoints.ContextSize = sizeof(VisualTestContext);
    entryPoints.ClientNew = on_client_new;
    entryPoints.ClientFree = on_client_free;

    rdpContext *context = freerdp_client_context_new(&entryPoints);
    if (!context) {
        fprintf(stderr, "[rdp-visual] freerdp_client_context_new failed\n");
        return 1;
    }
    freerdp *instance = context->instance;

    VisualTestContext *vctx = (VisualTestContext *)context;
    vctx->initial_w = initial_w;
    vctx->initial_h = initial_h;
    vctx->resize_w = resize_w;
    vctx->resize_h = resize_h;
    vctx->timeout_sec = timeout_sec;
    vctx->dump_dir = dump_dir;
    vctx->probe_h264 = probe_h264;
    vctx->orig_surface_command = NULL;
    vctx->avc_frames = 0;
    vctx->avc_bytes = 0;
    vctx->stage = STAGE_INITIAL_CAPTURE;

    rdpSettings *settings = instance->context->settings;
    freerdp_settings_set_string(settings, FreeRDP_ServerHostname, host);
    freerdp_settings_set_uint32(settings, FreeRDP_ServerPort, port);
    freerdp_settings_set_string(settings, FreeRDP_Username, user);
    freerdp_settings_set_string(settings, FreeRDP_Password, password);
    freerdp_settings_set_uint32(settings, FreeRDP_DesktopWidth, initial_w);
    freerdp_settings_set_uint32(settings, FreeRDP_DesktopHeight, initial_h);
    freerdp_settings_set_uint32(settings, FreeRDP_ColorDepth, 32);

    /* KRdp PAM auth uses TLS security without NLA and reads credentials from TS_INFO_PACKET */
    freerdp_settings_set_bool(settings, FreeRDP_TlsSecurity, TRUE);
    freerdp_settings_set_bool(settings, FreeRDP_NlaSecurity, FALSE);
    freerdp_settings_set_bool(settings, FreeRDP_RdpSecurity, FALSE);
    freerdp_settings_set_bool(settings, FreeRDP_AutoLogonEnabled, TRUE);
    freerdp_settings_set_bool(settings, FreeRDP_IgnoreCertificate, TRUE);

    printf("[rdp-visual] Connecting to %s:%u as %s (%ux%u -> %ux%u)...\n",
           host, port, user, initial_w, initial_h, resize_w, resize_h);
    fflush(stdout);

    if (!freerdp_connect(instance)) {
        fprintf(stderr, "[rdp-visual] freerdp_connect failed (err=0x%x)\n",
                freerdp_get_last_error(instance->context));
        freerdp_client_context_free(context);
        return 1;
    }

    double deadline = now_sec() + (double)timeout_sec;
    while (!freerdp_shall_disconnect_context(instance->context) && vctx->stage != STAGE_DONE) {
        if (now_sec() >= deadline) {
            rdpGdi *gdi = instance->context->gdi;
            fprintf(stderr,
                    "[rdp-visual] Timed out after %ds (stage=%d, initA=%d, initB=%d, resizeSent=%d, resized=%d, resA=%d, resB=%d, gfx=%p, disp=%p, dispReady=%d)\n",
                    timeout_sec, vctx->stage, vctx->seen_initial_a, vctx->seen_initial_b,
                    vctx->resize_sent, vctx->resized_observed, vctx->seen_resized_a, vctx->seen_resized_b,
                    (void *)vctx->gfx, (void *)vctx->disp, vctx->disp_ready);
            if (gdi && gdi->primary_buffer && gdi->width >= 64 && gdi->height >= 64) {
                Rgb tl = sample_patch(gdi, gdi->width / 4, gdi->height / 4);
                Rgb tr = sample_patch(gdi, (gdi->width * 3) / 4, gdi->height / 4);
                Rgb bl = sample_patch(gdi, gdi->width / 4, (gdi->height * 3) / 4);
                Rgb br = sample_patch(gdi, (gdi->width * 3) / 4, (gdi->height * 3) / 4);
                fprintf(stderr,
                        "[rdp-visual] Sampled %dx%d: TL=(%d,%d,%d) TR=(%d,%d,%d) BL=(%d,%d,%d) BR=(%d,%d,%d)\n",
                        gdi->width, gdi->height,
                        tl.r, tl.g, tl.b, tr.r, tr.g, tr.b, bl.r, bl.g, bl.b, br.r, br.g, br.b);
            }
            break;
        }

        if (vctx->stage == STAGE_WAIT_RESIZE && !vctx->resize_sent && vctx->disp_ready) {
            if (!send_resize(vctx))
                break;
        }

        HANDLE handles[64];
        DWORD count = freerdp_get_event_handles(instance->context, handles, 63);
        if (count == 0) {
            fprintf(stderr, "[rdp-visual] freerdp_get_event_handles returned 0\n");
            break;
        }
        HANDLE chan_handle = freerdp_channels_get_event_handle(instance);
        if (chan_handle) {
            handles[count++] = chan_handle;
        }

        DWORD wait_rc = WaitForMultipleObjects(count, handles, FALSE, 250);
        if (wait_rc == WAIT_FAILED) {
            fprintf(stderr, "[rdp-visual] WaitForMultipleObjects failed\n");
            break;
        }

        if (!freerdp_check_event_handles(instance->context)) {
            fprintf(stderr, "[rdp-visual] freerdp_check_event_handles failed\n");
            break;
        }
        if (!freerdp_channels_check_fds(instance->context->channels, instance)) {
            fprintf(stderr, "[rdp-visual] freerdp_channels_check_fds failed\n");
            break;
        }

        if (vctx->probe_h264) {
            if (vctx->avc_frames >= 1) {
                vctx->stage = STAGE_DONE;
            }
            continue;
        }

        /* Also inspect framebuffer in case RDPGFX updated surfaces outside EndPaint */
        if (vctx->stage == STAGE_WAIT_RESIZE && vctx->resize_sent && instance->context->gdi) {
            if ((uint32_t)instance->context->gdi->width == vctx->resize_w &&
                (uint32_t)instance->context->gdi->height == vctx->resize_h) {
                vctx->resized_observed = true;
                vctx->stage = STAGE_RESIZED_CAPTURE;
            }
        }
        inspect_framebuffer(vctx);
    }

    int exit_code = (vctx->stage == STAGE_DONE) ? 0 : 1;
    if (exit_code == 0) {
        if (vctx->probe_h264) {
            printf("[rdp-visual] SUCCESS: received %u H.264/AVC GFX frames (%llu bytes)!\n",
                   vctx->avc_frames, (unsigned long long)vctx->avc_bytes);
        } else {
            printf("[rdp-visual] SUCCESS: verified initial & resized 4-quadrant live painting!\n");
        }
    } else if (vctx->probe_h264) {
        fprintf(stderr, "[rdp-visual] FAILED: expected >= 1 H.264/AVC GFX frame, received %u\n",
                vctx->avc_frames);
    }

    freerdp_disconnect(instance);
    freerdp_client_context_free(context);
    return exit_code;
}
