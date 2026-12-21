#pragma once
#include <gtk/gtk.h>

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
static void install_tray(GtkWindow* win, const char* file) {
  if (!g_file_test(file, G_FILE_TEST_IS_REGULAR)) return;
  auto* icon = gtk_status_icon_new_from_file(file);
  gtk_status_icon_set_tooltip_text(icon, "YotaVPN");
  g_object_set_data_full(G_OBJECT(win), "yota-tray", icon, g_object_unref);
  g_signal_connect_object(icon, "activate", G_CALLBACK(tray_present), win, G_CONNECT_SWAPPED);
  g_signal_connect_object(icon, "notify::embedded", G_CALLBACK(tray_changed), win, G_CONNECT_DEFAULT);
  g_signal_connect(win, "window-state-event", G_CALLBACK(tray_state), icon);
}
G_GNUC_END_IGNORE_DEPRECATIONS
