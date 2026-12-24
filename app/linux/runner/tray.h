#pragma once
#include <gtk/gtk.h>
#include <flutter_linux/flutter_linux.h>

// GTK3 XEmbed. A shell without a tray must always keep a taskbar entry.
G_GNUC_BEGIN_IGNORE_DEPRECATIONS
static void tray_present(GtkWindow* win) {
  gtk_widget_show(GTK_WIDGET(win));
  gtk_window_deiconify(win);
  gtk_window_present(win);
}
static gboolean tray_state(GtkWidget* widget, GdkEventWindowState* event, gpointer data) {
  if ((event->changed_mask & GDK_WINDOW_STATE_ICONIFIED) &&
      (event->new_window_state & GDK_WINDOW_STATE_ICONIFIED) &&
      gtk_status_icon_is_embedded(GTK_STATUS_ICON(data))) {
    gtk_widget_hide(widget);
  }
  return FALSE;
}
static void tray_changed(GtkStatusIcon* icon, GParamSpec*, gpointer data) {
  if (!gtk_status_icon_is_embedded(icon) && !gtk_widget_get_visible(GTK_WIDGET(data)))
    tray_present(GTK_WINDOW(data));
}
static void tray_popup(GtkStatusIcon* icon, guint button, guint time, gpointer menu) {
  gtk_menu_popup(GTK_MENU(menu), nullptr, nullptr, gtk_status_icon_position_menu,
                 icon, button, time);
}
static void tray_pick(GtkMenuItem*, gpointer data) {
  auto* win = GTK_WINDOW(data);
  tray_present(win);
  auto* channel = FL_METHOD_CHANNEL(g_object_get_data(G_OBJECT(win), "yota-picker"));
  fl_method_channel_invoke_method(channel, "pickProfile", nullptr, nullptr, nullptr, nullptr);
}
static void tray_quit(GtkMenuItem*, gpointer data) {
  gtk_window_close(GTK_WINDOW(data));
}
static void install_tray(GtkWindow* win, const char* file, FlBinaryMessenger* messenger) {
  if (!g_file_test(file, G_FILE_TEST_IS_REGULAR)) return;
  auto* icon = gtk_status_icon_new_from_file(file);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  auto* channel = fl_method_channel_new(messenger, "io.yotavpn/tray", FL_METHOD_CODEC(codec));
  g_object_set_data_full(G_OBJECT(win), "yota-picker", channel, g_object_unref);
  auto* menu = gtk_menu_new();
  g_object_set_data_full(G_OBJECT(win), "yota-menu", g_object_ref_sink(menu), g_object_unref);
  auto* pick = gtk_menu_item_new_with_label("Выбрать сервер…");
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), pick);
  gtk_widget_show(pick);
  g_signal_connect_object(pick, "activate", G_CALLBACK(tray_pick), win, G_CONNECT_DEFAULT);
  auto* quit = gtk_menu_item_new_with_label("Выход");
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), quit);
  gtk_widget_show(quit);
  g_signal_connect_object(quit, "activate", G_CALLBACK(tray_quit), win, G_CONNECT_DEFAULT);
  g_signal_connect_object(icon, "popup-menu", G_CALLBACK(tray_popup), menu, G_CONNECT_DEFAULT);
  gtk_status_icon_set_tooltip_text(icon, "YotaVPN");
  g_object_set_data_full(G_OBJECT(win), "yota-tray", icon, g_object_unref);
  g_signal_connect_object(icon, "activate", G_CALLBACK(tray_present), win, G_CONNECT_SWAPPED);
  g_signal_connect_object(icon, "notify::embedded", G_CALLBACK(tray_changed), win, G_CONNECT_DEFAULT);
  g_signal_connect(win, "window-state-event", G_CALLBACK(tray_state), icon);
}
G_GNUC_END_IGNORE_DEPRECATIONS
