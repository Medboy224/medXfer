// medXfer's relay to the system's libmpv (plan J8, WP-8.2b, decision D8).
//
// media_kit_video's plugin links libmpv. Linked to it directly, the app needs one libmpv to
// start at all, and one of a given number: libmpv.so.1 on Ubuntu 22.04 and Zorin 17,
// libmpv.so.2 on Ubuntu 24.04 and Debian 12. The plugin is linked to this relay instead: it
// carries the seven functions the plugin calls, and passes each call to the libmpv of the
// system, found when a video first plays: the one media_kit already opened (libmpv.so,
// libmpv.so.2, libmpv.so.1, in the order media_kit tries them), else the first of them there.
// Without any, the app starts all the same, and the calls fail: media_kit says libmpv is missing
// before a video gets here. No code of mpv is in this file: its headers give the types only.

#include <dlfcn.h>
#include <pthread.h>
#include <stddef.h>
#include <stdint.h>

#include <mpv/client.h>
#include <mpv/render.h>

static const char *const kNames[] = {"libmpv.so", "libmpv.so.2", "libmpv.so.1"};

static void *library;
static pthread_once_t once = PTHREAD_ONCE_INIT;

static struct {
  int (*set_option_string)(mpv_handle *, const char *, const char *);
  int (*get_property)(mpv_handle *, const char *, mpv_format, void *);
  void (*free_node_contents)(mpv_node *);
  int (*render_context_create)(mpv_render_context **, mpv_handle *, mpv_render_param *);
  void (*render_context_set_update_callback)(mpv_render_context *, mpv_render_update_fn, void *);
  int (*render_context_render)(mpv_render_context *, mpv_render_param *);
  void (*render_context_free)(mpv_render_context *);
} syms;

// Reject symbols resolving to this relay wrapper itself to avoid self-recursion.
static void *resolve_sym(const char *name, uintptr_t self) {
  if (library == NULL) return NULL;
  void *fn = dlsym(library, name);
  return (uintptr_t)fn == self ? NULL : fn;
}

static void find_library(void) {
  // The one media_kit opened first: the same instance of mpv as its player's.
  for (size_t i = 0; i < sizeof kNames / sizeof kNames[0] && library == NULL; i++) {
    library = dlopen(kNames[i], RTLD_NOW | RTLD_NOLOAD);
  }
  for (size_t i = 0; i < sizeof kNames / sizeof kNames[0] && library == NULL; i++) {
    library = dlopen(kNames[i], RTLD_NOW | RTLD_GLOBAL);
  }
  if (library == NULL) return;
  syms.set_option_string = (int (*)(mpv_handle *, const char *, const char *))resolve_sym(
      "mpv_set_option_string", (uintptr_t)&mpv_set_option_string);
  syms.get_property = (int (*)(mpv_handle *, const char *, mpv_format, void *))resolve_sym(
      "mpv_get_property", (uintptr_t)&mpv_get_property);
  syms.free_node_contents = (void (*)(mpv_node *))resolve_sym(
      "mpv_free_node_contents", (uintptr_t)&mpv_free_node_contents);
  syms.render_context_create =
      (int (*)(mpv_render_context **, mpv_handle *, mpv_render_param *))resolve_sym(
          "mpv_render_context_create", (uintptr_t)&mpv_render_context_create);
  syms.render_context_set_update_callback =
      (void (*)(mpv_render_context *, mpv_render_update_fn, void *))resolve_sym(
          "mpv_render_context_set_update_callback",
          (uintptr_t)&mpv_render_context_set_update_callback);
  syms.render_context_render = (int (*)(mpv_render_context *, mpv_render_param *))resolve_sym(
      "mpv_render_context_render", (uintptr_t)&mpv_render_context_render);
  syms.render_context_free = (void (*)(mpv_render_context *))resolve_sym(
      "mpv_render_context_free", (uintptr_t)&mpv_render_context_free);
}

int mpv_set_option_string(mpv_handle *ctx, const char *name, const char *data) {
  pthread_once(&once, find_library);
  return syms.set_option_string == NULL ? MPV_ERROR_NOT_IMPLEMENTED
                                        : syms.set_option_string(ctx, name, data);
}

int mpv_get_property(mpv_handle *ctx, const char *name, mpv_format format, void *data) {
  pthread_once(&once, find_library);
  return syms.get_property == NULL ? MPV_ERROR_NOT_IMPLEMENTED
                                   : syms.get_property(ctx, name, format, data);
}

void mpv_free_node_contents(mpv_node *node) {
  pthread_once(&once, find_library);
  if (syms.free_node_contents != NULL) syms.free_node_contents(node);
}

int mpv_render_context_create(mpv_render_context **res, mpv_handle *mpv, mpv_render_param *params) {
  pthread_once(&once, find_library);
  return syms.render_context_create == NULL ? MPV_ERROR_NOT_IMPLEMENTED
                                            : syms.render_context_create(res, mpv, params);
}

void mpv_render_context_set_update_callback(mpv_render_context *ctx, mpv_render_update_fn callback, void *callback_ctx) {
  pthread_once(&once, find_library);
  if (syms.render_context_set_update_callback != NULL) {
    syms.render_context_set_update_callback(ctx, callback, callback_ctx);
  }
}

int mpv_render_context_render(mpv_render_context *ctx, mpv_render_param *params) {
  pthread_once(&once, find_library);
  return syms.render_context_render == NULL ? MPV_ERROR_NOT_IMPLEMENTED
                                            : syms.render_context_render(ctx, params);
}

void mpv_render_context_free(mpv_render_context *ctx) {
  pthread_once(&once, find_library);
  if (syms.render_context_free != NULL) syms.render_context_free(ctx);
}
