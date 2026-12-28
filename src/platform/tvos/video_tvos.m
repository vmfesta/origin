/* The Apple TV's video: two players behind core/video.h, and which one a film gets.
   AetherEngine (Frameworks/OriginAether.framework, tools/apple/aether) plays through the system's own player, so HDR10,
   HDR10+, HLG and Dolby Vision reach the TV as they are and the TV changes its mode for them. Its view lies under the
   app's OpenGL view, which is made see-through while it plays: the controls and the app's own subtitles stay above it.
   libmpv (platform/apple/video_apple.c, its functions named mpvv_ here) plays the rest: trailers, live channels, HLS
   addresses, SDR films, and any film AetherEngine could not open, from the place it had reached. It shows HDR in
   ordinary colours, so a film whose name did not say HDR moves to AetherEngine once libmpv has seen that it is.
   Everything here runs on the main thread, the app's own. */
#import <UIKit/UIKit.h>
#include "core/video.h"
#include "core/logurl.h"
#include "core/best.h"
#include "ui/gfx.h"
#include <SDL2/SDL.h>
#include <SDL2/SDL_syswm.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

extern int mpvv_audio_current(void);
extern int mpvv_audio_tracks(VidTrack *out, int max);
extern int mpvv_audio_unsupported(void);
extern void mpvv_buffer_ahead(int secs);
extern double mpvv_buffered_end(void);
extern double mpvv_duration(void);
extern const char *mpvv_error(void);
extern double mpvv_fps(void);
extern float mpvv_frame_rate(void);
extern void mpvv_frame_under(void);
extern int mpvv_has_media(void);
extern int mpvv_hdr(char *out, int cap);
extern int mpvv_height(void);
extern int mpvv_init(const char *appId);
extern int mpvv_live(void);
extern double mpvv_live_from(void);
extern void mpvv_load(const char *url);
extern int mpvv_load_at(const char *url, double sec);
extern unsigned mpvv_load_generation(void);
extern void mpvv_load_timed(const char *base, double durSec);
extern int mpvv_partial_plane(void);
extern void mpvv_pause(void);
extern void mpvv_play(void);
extern void mpvv_pump(void);
extern int mpvv_rate_supported(void);
extern double mpvv_reported_time(void);
extern void mpvv_seek(double sec);
extern void mpvv_seek_now(double sec, int exact);
extern void mpvv_select_audio(int idx);
extern void mpvv_select_text(int idx);
extern void mpvv_set_audio_delay(int ms);
extern int mpvv_set_crop(int sx, int sy, int sw, int sh, float dx, float dy, float dw, float dh);
extern int mpvv_set_rate(float rate);
extern void mpvv_set_surface(int w, int h);
extern void mpvv_set_volume(int pct, int easeMs);
extern void mpvv_set_window(float x, float y, float w, float h);
extern int mpvv_settling(void);
extern int mpvv_silent_ready(void);
extern void mpvv_silent_start(void);
extern int mpvv_start_dropped(void);
extern VidState mpvv_state(void);
extern int mpvv_text_tracks(VidTrack *out, int max);
extern double mpvv_time(void);
extern void mpvv_unload(void);
extern int mpvv_width(void);

/* ---- the framework ---- */
enum { A_PHASE, A_LIVE, A_SEEKING, A_TIME, A_DUR, A_BUF, A_W, A_H, A_FPS, A_FORMAT, A_AUDIO, A_TRACKS, A_N };
static struct {
  int (*start)(void *window);
  int (*load)(const char *url, double at, int paused, double audioDelay);
  void (*stop)(void);
  void (*pause)(int on);
  void (*seek)(double to, int exact);
  void (*rate)(float r);
  void (*volume)(float v);
  void (*audio_delay)(double s);
  void (*place)(double x, double y, double w, double h);
  void (*state)(double *out, int n);
  void (*error)(char *out, int cap);
  int (*track)(int audio, int i, char *lang, int langCap, char *name, int nameCap, char *codec, int codecCap, int *ch,
               int *forced);
  void (*select)(int audio, int i);
} A;
static int have; /* 0 not tried, 1 there, -1 not */
static UIView *glView; /* the app's own */

static UIWindow *window(void) {
  SDL_SysWMinfo i;
  SDL_VERSION(&i.version);
  SDL_Window *w = SDL_GL_GetCurrentWindow();
  if (!w || !SDL_GetWindowWMInfo(w, &i) || i.subsystem != SDL_SYSWM_UIKIT)
    return nil;
  return i.info.uikit.window;
}
static int engine(void) {
  if (have)
    return have > 0;
  have = -1;
  if (getenv("SB_NO_AETHER"))
    return 0;
  if (@available(tvOS 17.4, *)) {
  } else
    return 0;
  UIWindow *w = window();
  if (!w)
    return 0;
  Uint32 t0 = SDL_GetTicks();
  NSString *p = [NSBundle.mainBundle.bundlePath
      stringByAppendingPathComponent:@"Frameworks/OriginAether.framework/OriginAether"];
  void *lib = dlopen(p.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
  if (!lib) {
    fprintf(stderr, "[video] AetherEngine: %s\n", dlerror());
    return 0;
  }
#define L(f)                                                 \
  if (!(*(void **)&A.f = dlsym(lib, "oa_" #f))) {            \
    fprintf(stderr, "[video] AetherEngine lacks oa_" #f "\n"); \
    return 0;                                                \
  }
  // clang-format off
  L(start) L(load) L(stop) L(pause) L(seek) L(rate) L(volume) L(audio_delay) L(place) L(state) L(error) L(track)
  L(select)
  // clang-format on
#undef L
  if (!A.start((__bridge void *)w))
    return 0;
  glView = w.rootViewController.view;
  have = 1;
  fprintf(stderr, "[video] AetherEngine ready in %u ms\n", SDL_GetTicks() - t0);
  return 1;
}
static void see_through(int on) {
  glView.opaque = !on;
  glView.layer.opaque = !on;
  glView.backgroundColor = on ? UIColor.clearColor : UIColor.blackColor;
}

/* ---- the film ---- */
static int onA; /* AetherEngine has it */
static int film, endless; /* what the next load is (video_film_hint), taken by it */
static char label[1400];
static struct {
  char url[4200];
  int movable; /* a film with an end: it may change players */
  int live; /* a picture was shown, by either: kept when it changes players */
  int tried; /* AetherEngine has had this address, and will not get it again */
  double at; /* where it was last */
  int audio, text; /* the viewer's (or the app's) picks, -2 none made: given to the other player too */
  Uint32 t0;
} F;
static double S[A_N];
static double seekTo = -1; /* where a seek goes, until the picture is there */
static double seekAsked = -1; /* sent in video_pump: presses within one frame make one seek */
static int seekExact;
static int seekWait; /* frames before the engine's word of a seek counts */
static int paused, awake;
static float rate = 1;
static double delay; /* the sound's, seconds */
static char err[200];
static VidTrack aT[24], tT[24];
static int nA, nT;
static double sig;
static struct {
  double from, to, cur;
  Uint32 t0, ms;
  int on;
} V = { 100, 100, 100, 0, 0, 0 };
static struct {
  float x, y, w, h;
  int crop, sx, sy, sw, sh, set;
} R;

void video_film_hint(int isEndless, const char *l) {
  film = 1;
  endless = isEndless;
  snprintf(label, sizeof label, "%s", l ? l : "");
}
static int label_wants(void) { /* the name says HDR, Dolby Vision or 4K */
  char hdr[64];
  best_hdr_of(label, hdr, sizeof hdr);
  const char *res = best_res_of(label);
  return hdr[0] || (res && !strcmp(res, "4K"));
}
static void state_clear(void) {
  memset(S, 0, sizeof S);
  S[A_AUDIO] = -1;
  nA = nT = 0;
  sig = 0;
  seekTo = seekAsked = -1;
  seekWait = 0;
}
/* (the TV's screen saver: libmpv's films see to it themselves, video_apple.c) */
static void keep_awake(int on) {
  if (on == awake)
    return;
  awake = on;
  if (on)
    SDL_DisableScreenSaver();
  else
    SDL_EnableScreenSaver();
}
static void leave_a(void) {
  if (!onA)
    return;
  onA = 0;
  A.stop();
  see_through(0);
  keep_awake(0);
  state_clear();
}
static int start_a(double at) {
  if (!engine())
    return 0;
  F.tried = 1;
  err[0] = 0;
  mpvv_unload();
  state_clear();
  S[A_TIME] = at;
  F.at = at;
  F.t0 = SDL_GetTicks();
  if (!A.load(F.url, at, paused, delay))
    return 0;
  onA = 1;
  see_through(1);
  A.rate(rate);
  A.volume((float)(V.cur / 100));
  char host[160];
  fprintf(stderr, "[video] AetherEngine: load %s%s\n", log_url(F.url, host, sizeof host),
          at > 0 ? " (from a position)" : "");
  return 1;
}
static void begin(const char *u, double at) {
  int isFilm = film, noEnd = endless;
  film = endless = 0;
  leave_a();
  memset(&F, 0, sizeof F);
  F.audio = F.text = -2;
  snprintf(F.url, sizeof F.url, "%s", u);
  F.movable = isFilm && !noEnd && !strncmp(u, "http", 4) && strlen(u) < sizeof F.url;
  V.on = 0;
  V.cur = V.to = 100;
  if (F.movable && label_wants() && start_a(at))
    return;
  if (at > 0)
    mpvv_load_at(u, at);
  else
    mpvv_load(u);
}
/* AetherEngine could not play it: libmpv goes on from where it was */
static void to_mpv(const char *why) {
  double at = seekTo >= 0 ? seekTo : F.at;
  fprintf(stderr, "[video] AetherEngine: %s; libmpv goes on from %.1f s\n", why, at);
  leave_a();
  mpvv_load_at(F.url, at);
  if (paused)
    mpvv_pause();
  mpvv_set_volume((int)(V.to + 0.5), 0);
  V.on = 0;
  V.cur = V.to;
}
static void to_a(void) {
  F.tried = 1;
  if (!engine())
    return;
  double at = mpvv_time();
  fprintf(stderr, "[video] the film is HDR: AetherEngine goes on from %.1f s\n", at);
  paused = mpvv_state() == VID_PAUSED;
  if (!start_a(at)) {
    mpvv_load_at(F.url, at);
    if (paused)
      mpvv_pause();
  }
}

int video_init(const char *appId) {
  return mpvv_init(appId);
}
void video_buffer_ahead(int secs) {
  mpvv_buffer_ahead(secs);
}
void video_load(const char *u) {
  paused = 0;
  begin(u, 0);
}
int video_load_at(const char *u, double sec) {
  begin(u, sec);
  return 1;
}
void video_load_timed(const char *base, double durSec) {
  film = endless = 0;
  leave_a();
  memset(&F, 0, sizeof F);
  mpvv_load_timed(base, durSec);
}
int video_start_dropped(void) {
  return onA ? 0 : mpvv_start_dropped();
}
void video_unload(void) {
  leave_a();
  memset(&F, 0, sizeof F);
  film = endless = 0;
  paused = 0;
  V.on = 0;
  mpvv_unload();
}
void video_play(void) {
  paused = 0;
  if (onA)
    A.pause(0);
  else
    mpvv_play();
}
void video_pause(void) {
  paused = 1;
  if (onA)
    A.pause(1);
  else
    mpvv_pause();
}
void video_seek_now(double sec, int exact) {
  if (!onA) {
    mpvv_seek_now(sec, exact);
    return;
  }
  seekAsked = seekTo = sec < 0 ? 0 : sec;
  seekExact = exact;
}
void video_seek(double sec) {
  if (onA)
    video_seek_now(sec, 0);
  else
    mpvv_seek(sec);
}

/* ---- what the app reads ---- */
double video_time(void) {
  return !onA ? mpvv_time() : seekTo >= 0 ? seekTo : S[A_TIME];
}
double video_reported_time(void) {
  return !onA ? mpvv_reported_time() : S[A_LIVE] ? S[A_TIME] : -1;
}
double video_duration(void) {
  return onA ? S[A_DUR] : mpvv_duration();
}
double video_live_from(void) {
  return onA ? S[A_DUR] : mpvv_live_from();
}
double video_buffered_end(void) {
  return onA ? S[A_BUF] : mpvv_buffered_end();
}
VidState video_state(void) {
  if (!onA) {
    VidState s = mpvv_state();
    return s == VID_LOADING && F.live ? VID_BUFFERING : s; /* (it changed players: the film is not new) */
  }
  int p = (int)S[A_PHASE];
  if (p == VID_IDLE || p == VID_LOADING)
    return F.live ? VID_BUFFERING : VID_LOADING;
  if (paused && (p == VID_PLAYING || p == VID_BUFFERING))
    return VID_PAUSED; /* (a pause asked for a moment ago counts already) */
  return (VidState)p;
}
const char *video_error(void) {
  return onA ? err : mpvv_error();
}
int video_live(void) {
  return F.live || (onA ? S[A_LIVE] != 0 : mpvv_live());
}
int video_has_media(void) {
  return onA ? 1 : mpvv_has_media();
}
int video_settling(void) {
  return onA ? seekTo >= 0 || S[A_SEEKING] != 0 : mpvv_settling();
}
int video_width(void) {
  return onA ? (int)S[A_W] : mpvv_width();
}
int video_height(void) {
  return onA ? (int)S[A_H] : mpvv_height();
}
double video_fps(void) {
  return onA ? S[A_FPS] : mpvv_fps();
}
float video_frame_rate(void) {
  return 0;
}
int video_hdr(char *out, int cap) {
  if (!onA)
    return mpvv_hdr(out, cap);
  static const char *N[] = { "", "none", "HDR10", "HDR10+", "HLG", "DolbyVision" };
  int f = (int)S[A_FORMAT];
  const char *n = S[A_LIVE] && f > 0 && f < 6 ? N[f] : "";
  if (cap > 0)
    snprintf(out, (size_t)cap, "%s", n);
  return n[0] != 0;
}
int video_audio_unsupported(void) {
  return onA ? 0 : mpvv_audio_unsupported();
}
int video_audio_tracks(VidTrack *out, int max) {
  if (!onA)
    return mpvv_audio_tracks(out, max);
  int n = nA < max ? nA : max;
  memcpy(out, aT, (size_t)n * sizeof *out);
  return n;
}
int video_audio_current(void) {
  return onA ? (int)S[A_AUDIO] : mpvv_audio_current();
}
void video_select_audio(int idx) {
  F.audio = idx;
  if (!onA)
    mpvv_select_audio(idx);
  else if (idx >= 0 && idx < nA && idx != (int)S[A_AUDIO]) /* (another track is another opening of the film) */
    A.select(1, idx);
}
int video_text_tracks(VidTrack *out, int max) {
  if (!onA)
    return mpvv_text_tracks(out, max);
  int n = nT < max ? nT : max;
  memcpy(out, tT, (size_t)n * sizeof *out);
  return n;
}
void video_select_text(int idx) {
  F.text = idx;
  if (!onA)
    mpvv_select_text(idx);
  else
    A.select(0, idx < nT ? idx : -1);
}
int video_silent_ready(void) {
  return 1;
}
void video_silent_start(void) {}
unsigned video_load_generation(void) {
  return 0;
}
int video_partial_plane(void) {
  return 1;
}
void video_set_surface(int w, int h) {
  (void)w;
  (void)h;
}
void video_set_volume(int pct, int easeMs) {
  if (!onA)
    mpvv_set_volume(pct, easeMs);
  pct = pct < 0 ? 0 : pct > 100 ? 100 : pct;
  V.from = V.cur;
  V.to = pct;
  V.t0 = SDL_GetTicks();
  V.ms = (Uint32)(easeMs > 0 ? easeMs : 0);
  V.on = easeMs > 0;
  if (!V.on) {
    V.cur = pct;
    if (onA)
      A.volume(pct / 100.0f);
  }
}
int video_set_rate(float r) {
  rate = r;
  if (onA)
    A.rate(r);
  return mpvv_set_rate(r);
}
int video_rate_supported(void) {
  return 1;
}
void video_set_audio_delay(int ms) {
  double s = ms / 1000.0;
  mpvv_set_audio_delay(ms);
  if (s == delay)
    return;
  delay = s;
  if (onA)
    A.audio_delay(s);
}

/* ---- where the picture goes ---- */
void video_set_window(float x, float y, float w, float h) {
  mpvv_set_window(x, y, w, h);
  if (w < 1 || h < 1)
    return;
  R.x = x;
  R.y = y;
  R.w = w;
  R.h = h;
  R.crop = 0;
  R.set = 1;
}
int video_set_crop(int sx, int sy, int sw, int sh, float dx, float dy, float dw, float dh) {
  if (onA ? sw < 2 || sh < 2 || S[A_W] <= 0 || S[A_H] <= 0 || dw < 1 || dh < 1
          : !mpvv_set_crop(sx, sy, sw, sh, dx, dy, dw, dh))
    return 0;
  R.x = dx;
  R.y = dy;
  R.w = dw;
  R.h = dh;
  R.crop = 1;
  R.sx = sx;
  R.sy = sy;
  R.sw = sw;
  R.sh = sh;
  R.set = 1;
  return 1;
}
static void place(void) {
  float x = R.x, y = R.y, w = R.w, h = R.h;
  if (!R.set) {
    x = y = 0;
    w = SB_W;
    h = SB_H;
  }
  if (R.set && R.crop && S[A_W] > 0 && S[A_H] > 0) { /* the whole frame, so large that its part fills the box */
    float kx = R.w / (float)R.sw, ky = R.h / (float)R.sh;
    x = R.x - (float)R.sx * kx;
    y = R.y - (float)R.sy * ky;
    w = (float)S[A_W] * kx;
    h = (float)S[A_H] * ky;
  }
  int vx, vy, vw, vh, dw, dh;
  gfx_viewport(&vx, &vy, &vw, &vh);
  SDL_GL_GetDrawableSize(SDL_GL_GetCurrentWindow(), &dw, &dh);
  if (dw < 1 || dh < 1)
    return;
  A.place((vx + (double)x * vw / SB_W) / dw, (vy + (double)y * vh / SB_H) / dh, (double)w * vw / SB_W / dw,
          (double)h * vh / SB_H / dh);
}
void video_frame_under(void) {
  if (onA)
    place(); /* (its view is under the window: nothing is drawn here) */
  else
    mpvv_frame_under();
}

/* ---- the engine's news ---- */
static void tracks_read(void) {
  for (int au = 0; au < 2; au++) {
    VidTrack *t = au ? aT : tT;
    int n = 0;
    while (n < 24) {
      memset(&t[n], 0, sizeof t[n]);
      if (!A.track(au, n, t[n].lang, sizeof t[n].lang, t[n].name, sizeof t[n].name, t[n].codec, sizeof t[n].codec,
                   &t[n].channels, &t[n].forced))
        break;
      t[n].idx = n;
      if (!t[n].name[0])
        snprintf(t[n].name, sizeof t[n].name, "%s", t[n].lang);
      const char *c = t[n].codec; /* named as libmpv's are */
      const char *as = !strcmp(c, "subrip") ? "srt" : !strcmp(c, "hdmv_pgs_subtitle") ? "pgs"
                       : !strcmp(c, "dvd_subtitle") ? "vobsub" : !strncmp(c, "pcm", 3) ? "pcm" : NULL;
      if (as)
        snprintf(t[n].codec, sizeof t[n].codec, "%s", as);
      n++;
    }
    if (au)
      nA = n;
    else
      nT = n;
  }
  fprintf(stderr, "[video] tracks: %d audio, %d text\n", nA, nT);
}
#define A_OPEN_MS 45000 /* no picture after this long: libmpv tries */
void video_pump(void) {
  mpvv_pump();
  if (!onA) {
    char hdr[24];
    if (mpvv_live()) {
      F.live = F.url[0] != 0;
      if (F.movable && !F.tried && !mpvv_settling() && mpvv_hdr(hdr, sizeof hdr) && strcmp(hdr, "none"))
        to_a();
    }
    return;
  }
  A.state(S, A_N);
  int p = (int)S[A_PHASE];
  if (S[A_LIVE] && !F.live) {
    char h[24];
    video_hdr(h, sizeof h);
    fprintf(stderr, "[video] first picture %u ms after the load: %dx%d %s\n", SDL_GetTicks() - F.t0, (int)S[A_W],
            (int)S[A_H], h);
  }
  if (p == VID_ERROR) {
    A.error(err, sizeof err);
    to_mpv(err);
    return;
  }
  if (!S[A_LIVE] && SDL_GetTicks() - F.t0 > A_OPEN_MS) {
    to_mpv("no picture");
    return;
  }
  if (S[A_LIVE])
    F.live = 1;
  if (S[A_TIME] > 0 && seekTo < 0)
    F.at = S[A_TIME];
  if (S[A_TRACKS] != sig && p != VID_LOADING) {
    sig = S[A_TRACKS];
    int had = nA + nT;
    tracks_read();
    if (!had) { /* the picks made with libmpv, once */
      if (F.audio >= 0 && F.audio < nA && F.audio != (int)S[A_AUDIO])
        A.select(1, F.audio);
      if (F.text >= 0 && F.text < nT)
        A.select(0, F.text);
    }
  }
  if (seekAsked >= 0) {
    fprintf(stderr, "[video] seek to %.1f s\n", seekAsked);
    A.seek(seekAsked, seekExact);
    seekAsked = -1;
    seekWait = 2;
  } else if (seekWait > 0)
    seekWait--;
  else if (seekTo >= 0 && !S[A_SEEKING] && p != VID_LOADING)
    seekTo = -1;
  if (V.on) {
    Uint32 el = SDL_GetTicks() - V.t0;
    double k = el >= V.ms ? 1 : (double)el / V.ms;
    V.cur = V.from + (V.to - V.from) * k;
    V.on = k < 1;
    A.volume((float)(V.cur / 100));
  }
  static VidState was;
  VidState st = video_state();
  if (st != was) {
    static const char *nm[] = { "idle", "loading", "playing", "paused", "buffering", "ended", "error" };
    fprintf(stderr, "[video] AetherEngine %s at %.1f s of %.1f\n", nm[st], S[A_TIME], S[A_DUR]);
    was = st;
  }
  keep_awake(st == VID_PLAYING || ((st == VID_LOADING || st == VID_BUFFERING) && !paused));
}
