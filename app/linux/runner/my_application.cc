#include "my_application.h"

#include <clocale>

#include <flutter_linux/flutter_linux.h>
#include <gio/gio.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

namespace {
constexpr guint kMaxPendingSharedPaths = 1024;
}  // namespace

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* window;
  FlMethodChannel* share_channel;
  gboolean share_ready;
  GPtrArray* pending_shared;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  (void)self;
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

static void share_method_call_cb(FlMethodChannel* channel,
                                 FlMethodCall* method_call,
                                 gpointer user_data) {
  (void)channel;
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (g_strcmp0(method, "takeInitial") == 0) {
    self->share_ready = TRUE;
    g_autoptr(FlValue) list = fl_value_new_list();
    if (self->pending_shared != nullptr) {
      for (guint i = 0; i < self->pending_shared->len; ++i) {
        const gchar* path =
            static_cast<const gchar*>(g_ptr_array_index(self->pending_shared, i));
        fl_value_append_take(list, fl_value_new_string(path));
      }
      g_ptr_array_set_size(self->pending_shared, 0);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(list));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  g_autoptr(GError) error = nullptr;
  fl_method_call_respond(method_call, response, &error);
}

static void window_destroy_cb(GtkWidget* widget, gpointer user_data) {
  (void)widget;
  MyApplication* self = MY_APPLICATION(user_data);
  self->window = nullptr;
  if (self->share_channel != nullptr) {
    fl_method_channel_set_method_call_handler(self->share_channel, nullptr,
                                              nullptr, nullptr);
    g_clear_object(&self->share_channel);
  }
  self->share_ready = FALSE;
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  if (self->window != nullptr) {
    gtk_window_present(self->window);
    return;
  }

  // libmpv (videos and songs, WP-8.2b) refuses to start unless numbers are written the C way:
  // GTK took the user's locale at its start (a decimal comma in French), and the app closed
  // as a video opened (Zorin 17, 25 November 2026). Numbers only; the rest stays the user's.
  setlocale(LC_NUMERIC, "C");
  gtk_window_set_default_icon_name("com.exansial.medxfer");
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->window = window;
  g_signal_connect(window, "destroy", G_CALLBACK(window_destroy_cb), self);

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "medXfer");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "medXfer");
  }

  gtk_window_set_default_size(window, 960, 640);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  // Single-instance shell handoff channel (lib/platform/incoming_share.dart, #493).
  FlEngine* engine = fl_view_get_engine(view);
  FlBinaryMessenger* messenger = fl_engine_get_binary_messenger(engine);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->share_channel = fl_method_channel_new(
      messenger, "dev.medxfer.app/share", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->share_channel,
                                            share_method_call_cb, self, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::command_line (cold start and remote single-instance handoff, #493).
static gint my_application_command_line(GApplication* application,
                                        GApplicationCommandLine* command_line) {
  MyApplication* self = MY_APPLICATION(application);
  gint argc = 0;
  gchar** argv = g_application_command_line_get_arguments(command_line, &argc);

  // Resolve file:// URIs and relative paths against the invoking process's cwd.
  g_autoptr(GPtrArray) paths = g_ptr_array_new_with_free_func(g_free);
  for (gint i = 1; i < argc; ++i) {
    if (argv[i] == nullptr || argv[i][0] == '\0' || argv[i][0] == '-') continue;
    g_autoptr(GFile) file =
        g_application_command_line_create_file_for_arg(command_line, argv[i]);
    if (file == nullptr) continue;
    gchar* local_path = g_file_get_path(file);
    if (local_path != nullptr && local_path[0] != '\0') {
      g_ptr_array_add(paths, local_path);
    } else {
      g_free(local_path);
    }
    if (paths->len >= kMaxPendingSharedPaths) break;
  }
  g_strfreev(argv);

  if (self->window == nullptr) {
    g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
    self->dart_entrypoint_arguments = g_new0(gchar*, paths->len + 1);
    for (guint i = 0; i < paths->len; ++i) {
      self->dart_entrypoint_arguments[i] =
          g_strdup(static_cast<const gchar*>(g_ptr_array_index(paths, i)));
    }
    g_application_activate(application);
  } else {
    gtk_window_present(self->window);
    if (paths->len > 0) {
      if (self->share_ready && self->share_channel != nullptr) {
        g_autoptr(FlValue) list = fl_value_new_list();
        for (guint i = 0; i < paths->len; ++i) {
          const gchar* path =
              static_cast<const gchar*>(g_ptr_array_index(paths, i));
          fl_value_append_take(list, fl_value_new_string(path));
        }
        fl_method_channel_invoke_method(self->share_channel, "shared", list,
                                        nullptr, nullptr, nullptr);
      } else {
        if (self->pending_shared == nullptr) {
          self->pending_shared = g_ptr_array_new_with_free_func(g_free);
        }
        for (guint i = 0;
             i < paths->len && self->pending_shared->len < kMaxPendingSharedPaths;
             ++i) {
          const gchar* path =
              static_cast<const gchar*>(g_ptr_array_index(paths, i));
          g_ptr_array_add(self->pending_shared, g_strdup(path));
        }
      }
    }
  }

  return 0;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  if (self->share_channel != nullptr) {
    fl_method_channel_set_method_call_handler(self->share_channel, nullptr,
                                              nullptr, nullptr);
    g_clear_object(&self->share_channel);
  }
  if (self->pending_shared != nullptr) {
    g_ptr_array_unref(self->pending_shared);
    self->pending_shared = nullptr;
  }
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->command_line = my_application_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {
  self->window = nullptr;
  self->share_channel = nullptr;
  self->share_ready = FALSE;
  self->pending_shared = nullptr;
}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  // Use D-Bus single-instance mode when a session bus is available; fall back
  // to non-unique in minimal headless environments without D-Bus (#493).
  g_autoptr(GError) bus_error = nullptr;
  g_autoptr(GDBusConnection) bus =
      g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &bus_error);
  GApplicationFlags flags = G_APPLICATION_HANDLES_COMMAND_LINE;
  if (bus == nullptr) {
    flags = static_cast<GApplicationFlags>(flags | G_APPLICATION_NON_UNIQUE);
  }

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     flags, nullptr));
}
