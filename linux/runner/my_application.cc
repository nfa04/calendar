#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <string.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  // The one window; a second start of the app shows it instead.
  GtkWindow* window;
  // Tells the app about a later start's "--open-day=yyyy-mm-dd" (a tapped
  // reminder), and takes its requests: show the window, keep running when
  // it is closed (to remind), start at login.
  FlMethodChannel* app_channel;
  // Closing the window hides it; the app goes on in the background.
  gboolean keep_running;
  // Started at login with "--background": the window stays hidden.
  gboolean start_hidden;
};

static const char kOpenDay[] = "--open-day=";
static const char kBackground[] = "--background";

static gboolean has_argument(gchar** arguments, const char* argument) {
  for (gchar** a = arguments; a != nullptr && *a != nullptr; a++) {
    if (g_strcmp0(*a, argument) == 0) return TRUE;
  }
  return FALSE;
}

// Asks the desktop (the Background portal) to let the app run without a
// window and, with [autostart], to start it hidden at login.
static void request_background(const gchar* reason, gboolean autostart) {
  g_autoptr(GError) error = nullptr;
  g_autoptr(GDBusConnection) bus =
      g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &error);
  if (bus == nullptr) return;
  GVariantBuilder options;
  g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);
  g_variant_builder_add(&options, "{sv}", "reason",
                        g_variant_new_string(reason));
  g_variant_builder_add(&options, "{sv}", "autostart",
                        g_variant_new_boolean(autostart));
  const gchar* commandline[] = {"calendar_masha", kBackground, nullptr};
  g_variant_builder_add(&options, "{sv}", "commandline",
                        g_variant_new_strv(commandline, -1));
  g_dbus_connection_call(bus, "org.freedesktop.portal.Desktop",
                         "/org/freedesktop/portal/desktop",
                         "org.freedesktop.portal.Background",
                         "RequestBackground",
                         g_variant_new("(sa{sv})", "", &options), nullptr,
                         G_DBUS_CALL_FLAGS_NONE, -1, nullptr, nullptr, nullptr);
}

static void app_method_cb(FlMethodChannel* channel, FlMethodCall* call,
                          gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* name = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  if (strcmp(name, "show") == 0) {
    if (self->window != nullptr) gtk_window_present(self->window);
  } else if (strcmp(name, "keepRunning") == 0 &&
             fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) {
    self->keep_running = fl_value_get_bool(args);
  } else if (strcmp(name, "runInBackground") == 0 &&
             fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
    FlValue* reason = fl_value_lookup_string(args, "reason");
    FlValue* autostart = fl_value_lookup_string(args, "autostart");
    request_background(
        reason != nullptr ? fl_value_get_string(reason) : "",
        autostart != nullptr && fl_value_get_bool(autostart));
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  fl_method_call_respond_success(call, nullptr, nullptr);
}

// Closing the window only hides it while the app reminds.
static gboolean window_delete_cb(GtkWidget* window, GdkEvent* event,
                                 MyApplication* self) {
  if (!self->keep_running) return FALSE;
  gtk_widget_hide(window);
  return TRUE;
}

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  if (self->start_hidden) return;
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  if (self->window != nullptr) {
    gtk_window_present(self->window);
    return;
  }
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->window = window;
  g_object_add_weak_pointer(G_OBJECT(window),
                            reinterpret_cast<gpointer*>(&self->window));
  g_signal_connect(window, "delete-event", G_CALLBACK(window_delete_cb), self);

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
    gtk_header_bar_set_title(header_bar, "Masha's Calendar");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "Masha's Calendar");
  }

  gtk_window_set_default_size(window, 1280, 720);

  // Window icon: the themed one when installed (flatpak, .desktop), else the
  // copy shipped in the bundle so running the bundle directly shows it too.
  gtk_window_set_icon_name(window, APPLICATION_ID);
  {
    g_autofree gchar* exe = g_file_read_link("/proc/self/exe", nullptr);
    if (exe != nullptr) {
      g_autofree gchar* dir = g_path_get_dirname(exe);
      g_autofree gchar* icon = g_build_filename(dir, "data", "icon.png", nullptr);
      if (g_file_test(icon, G_FILE_TEST_EXISTS)) {
        gtk_window_set_icon_from_file(window, icon, nullptr);
      }
    }
  }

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

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->app_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "org.nfa04.calendar/app", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->app_channel, app_method_cb,
                                            self, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::command_line, in the app's first process for
// every start of it: the first opens the window, a later one (a tapped
// reminder, say) shows it and passes on the day to open.
static int my_application_command_line(GApplication* application,
                                       GApplicationCommandLine* command_line) {
  MyApplication* self = MY_APPLICATION(application);
  gint argc = 0;
  g_auto(GStrv) arguments =
      g_application_command_line_get_arguments(command_line, &argc);
  if (self->window == nullptr) {
    // Strip out the first argument as it is the binary name.
    g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
    self->dart_entrypoint_arguments =
        g_strdupv(argc > 0 ? arguments + 1 : arguments);
    self->start_hidden = has_argument(arguments, kBackground);
    g_application_activate(application);
    return 0;
  }
  // Started at login again, say: nothing to show.
  if (has_argument(arguments, kBackground)) return 0;
  for (gint i = 1; i < argc; i++) {
    if (g_str_has_prefix(arguments[i], kOpenDay) &&
        self->app_channel != nullptr) {
      g_autoptr(FlValue) day =
          fl_value_new_string(arguments[i] + strlen(kOpenDay));
      fl_method_channel_invoke_method(self->app_channel, "open", day, nullptr,
                                      nullptr, nullptr);
    }
  }
  gtk_window_present(self->window);
  return 0;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->app_channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->command_line = my_application_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // One instance: starting the app again (from a reminder) shows the open
  // window.
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_HANDLES_COMMAND_LINE, nullptr));
}
