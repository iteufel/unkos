#include <gio/gdesktopappinfo.h>
#include <gtk/gtk.h>
#include <gtk-layer-shell.h>
#include <string.h>

static gboolean launch_app(GtkWidget *source, GAppInfo *app)
{
    GdkAppLaunchContext *context = gdk_display_get_app_launch_context(gtk_widget_get_display(source));
    gdk_app_launch_context_set_timestamp(context, gtk_get_current_event_time());
    GError *error = NULL;

    gboolean launched = g_app_info_launch(app, NULL, G_APP_LAUNCH_CONTEXT(context), &error);
    if (!launched) {
        GtkWidget *dialog = gtk_message_dialog_new(GTK_WINDOW(gtk_widget_get_toplevel(source)),
            GTK_DIALOG_MODAL | GTK_DIALOG_DESTROY_WITH_PARENT, GTK_MESSAGE_ERROR, GTK_BUTTONS_CLOSE,
            "Could not open %s", g_app_info_get_display_name(app));
        gtk_message_dialog_format_secondary_text(GTK_MESSAGE_DIALOG(dialog), "%s", error->message);
        g_signal_connect_swapped(dialog, "response", G_CALLBACK(gtk_widget_destroy), dialog);
        gtk_widget_show(dialog);
        g_clear_error(&error);
    }
    g_object_unref(context);
    return launched;
}

static void launch(GtkListBox *list, GtkListBoxRow *row, gpointer data)
{
    (void)data;
    GAppInfo *app = g_object_get_data(G_OBJECT(row), "app");
    if (launch_app(GTK_WIDGET(list), app))
        gtk_widget_destroy(gtk_widget_get_toplevel(GTK_WIDGET(list)));
}

static gboolean matches(GtkListBoxRow *row, gpointer data)
{
    GtkEntry *search = GTK_ENTRY(data);
    const char *name = g_object_get_data(G_OBJECT(row), "search-name");
    g_autofree char *query = g_utf8_casefold(gtk_entry_get_text(search), -1);
    return strstr(name, query) != NULL;
}

static void search_changed(GtkSearchEntry *search, GtkListBox *list)
{
    (void)search;
    gtk_list_box_invalidate_filter(list);
}

static void search_enter(GtkEntry *search, GtkListBox *list)
{
    (void)search;
    GList *rows = gtk_container_get_children(GTK_CONTAINER(list));
    for (GList *item = rows; item; item = item->next) {
        if (gtk_widget_get_child_visible(GTK_WIDGET(item->data))) {
            launch(list, GTK_LIST_BOX_ROW(item->data), NULL);
            break;
        }
    }
    g_list_free(rows);
}

static gint compare_apps(gconstpointer first, gconstpointer second)
{
    return g_utf8_collate(g_app_info_get_display_name(G_APP_INFO(first)),
                         g_app_info_get_display_name(G_APP_INFO(second)));
}

static void add_apps(GtkListBox *list)
{
    GList *apps = g_list_sort(g_app_info_get_all(), compare_apps);
    for (GList *item = apps; item; item = item->next) {
        GAppInfo *app = G_APP_INFO(item->data);
        if (!g_app_info_should_show(app))
            continue;

        const char *name = g_app_info_get_display_name(app);
        GIcon *icon = g_app_info_get_icon(app);
        GtkWidget *row = gtk_list_box_row_new();
        GtkWidget *content = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 12);
        GtkWidget *image = icon ? gtk_image_new_from_gicon(icon, GTK_ICON_SIZE_BUTTON)
                                : gtk_image_new_from_icon_name("application-x-executable", GTK_ICON_SIZE_BUTTON);
        GtkWidget *label = gtk_label_new(name);
        gtk_image_set_pixel_size(GTK_IMAGE(image), 20);
        gtk_label_set_xalign(GTK_LABEL(label), 0);
        gtk_label_set_ellipsize(GTK_LABEL(label), PANGO_ELLIPSIZE_END);
        gtk_box_pack_start(GTK_BOX(content), image, FALSE, FALSE, 0);
        gtk_box_pack_start(GTK_BOX(content), label, TRUE, TRUE, 0);
        gtk_widget_set_tooltip_text(row, name);
        gtk_container_add(GTK_CONTAINER(row), content);
        g_object_set_data_full(G_OBJECT(row), "app", g_object_ref(app), g_object_unref);
        g_object_set_data_full(G_OBJECT(row), "search-name", g_utf8_casefold(name, -1), g_free);
        gtk_container_add(GTK_CONTAINER(list), row);
    }
    g_list_free_full(apps, g_object_unref);
}

static gboolean dismiss_on_escape(GtkWidget *window, GdkEventKey *event, gpointer data)
{
    (void)data;
    if (event->keyval != GDK_KEY_Escape)
        return FALSE;
    gtk_widget_destroy(window);
    return TRUE;
}

static void load_style(void)
{
    GtkCssProvider *style = gtk_css_provider_new();
    gtk_css_provider_load_from_path(style, "/usr/share/unios/desktop/app-menu.css", NULL);
    gtk_style_context_add_provider_for_screen(gdk_screen_get_default(), GTK_STYLE_PROVIDER(style),
                                              GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    g_object_unref(style);
}

static void show_menu(GtkApplication *application, gpointer data)
{
    (void)data;
    GList *windows = gtk_application_get_windows(application);
    if (windows) {
        gtk_widget_destroy(windows->data);
        return;
    }

    load_style();

    GtkWidget *window = gtk_application_window_new(application);
    gtk_widget_set_name(window, "app-menu");
    gtk_window_set_title(GTK_WINDOW(window), "Start");
    GdkVisual *visual = gdk_screen_get_rgba_visual(gtk_widget_get_screen(window));
    if (visual)
        gtk_widget_set_visual(window, visual);
    gtk_layer_init_for_window(GTK_WINDOW(window));
    gtk_layer_set_layer(GTK_WINDOW(window), GTK_LAYER_SHELL_LAYER_OVERLAY);
    gtk_layer_set_anchor(GTK_WINDOW(window), GTK_LAYER_SHELL_EDGE_LEFT, TRUE);
    gtk_layer_set_anchor(GTK_WINDOW(window), GTK_LAYER_SHELL_EDGE_BOTTOM, TRUE);
    gtk_layer_set_margin(GTK_WINDOW(window), GTK_LAYER_SHELL_EDGE_LEFT, 14);
    gtk_layer_set_margin(GTK_WINDOW(window), GTK_LAYER_SHELL_EDGE_BOTTOM, 8);
    gtk_layer_set_keyboard_mode(GTK_WINDOW(window), GTK_LAYER_SHELL_KEYBOARD_MODE_EXCLUSIVE);

    GtkWidget *content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 10);
    gtk_widget_set_margin_top(content, 12);
    gtk_widget_set_margin_bottom(content, 12);
    gtk_widget_set_margin_start(content, 12);
    gtk_widget_set_margin_end(content, 12);
    GtkWidget *header = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8);
    GtkWidget *search = gtk_search_entry_new();
    GtkWidget *close = gtk_button_new_from_icon_name("window-close-symbolic", GTK_ICON_SIZE_BUTTON);
    gtk_entry_set_placeholder_text(GTK_ENTRY(search), "Search apps");
    gtk_widget_set_tooltip_text(close, "Close Start menu");
    gtk_box_pack_start(GTK_BOX(header), search, TRUE, TRUE, 0);
    gtk_box_pack_start(GTK_BOX(header), close, FALSE, FALSE, 0);
    gtk_box_pack_start(GTK_BOX(content), header, FALSE, FALSE, 0);

    GtkWidget *list = gtk_list_box_new();
    GtkWidget *scroll = gtk_scrolled_window_new(NULL, NULL);
    gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(scroll), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC);
    gtk_widget_set_size_request(scroll, 278, 228);
    gtk_container_add(GTK_CONTAINER(scroll), list);
    gtk_box_pack_start(GTK_BOX(content), scroll, TRUE, TRUE, 0);
    gtk_container_add(GTK_CONTAINER(window), content);
    add_apps(GTK_LIST_BOX(list));
    GtkWidget *empty = gtk_label_new("No matching apps");
    gtk_widget_set_name(empty, "empty-search");
    gtk_widget_show(empty);
    gtk_list_box_set_placeholder(GTK_LIST_BOX(list), empty);
    gtk_list_box_set_activate_on_single_click(GTK_LIST_BOX(list), TRUE);
    gtk_list_box_set_filter_func(GTK_LIST_BOX(list), matches, search, NULL);

    g_signal_connect(window, "key-press-event", G_CALLBACK(dismiss_on_escape), NULL);
    g_signal_connect_swapped(close, "clicked", G_CALLBACK(gtk_widget_destroy), window);
    g_signal_connect(search, "search-changed", G_CALLBACK(search_changed), list);
    g_signal_connect(search, "activate", G_CALLBACK(search_enter), list);
    g_signal_connect(list, "row-activated", G_CALLBACK(launch), NULL);
    gtk_widget_show_all(window);
    gtk_widget_grab_focus(search);
}

static void launch_shortcut(GtkButton *button, gpointer data)
{
    (void)data;
    GAppInfo *app = g_object_get_data(G_OBJECT(button), "app");
    launch_app(GTK_WIDGET(button), app);
}

static void add_shortcut(GtkBox *panel, const char *desktop_id, const char *label, const char *icon)
{
    GDesktopAppInfo *app = g_desktop_app_info_new(desktop_id);
    if (!app)
        return;

    GtkWidget *button = gtk_button_new();
    GtkWidget *content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 5);
    GtkWidget *image = gtk_image_new_from_icon_name(icon, GTK_ICON_SIZE_DIALOG);
    gtk_image_set_pixel_size(GTK_IMAGE(image), 30);
    gtk_widget_set_halign(image, GTK_ALIGN_CENTER);
    gtk_box_pack_start(GTK_BOX(content), image, FALSE, FALSE, 0);
    gtk_box_pack_start(GTK_BOX(content), gtk_label_new(label), FALSE, FALSE, 0);
    gtk_container_add(GTK_CONTAINER(button), content);
    g_object_set_data_full(G_OBJECT(button), "app", app, g_object_unref);
    g_signal_connect(button, "clicked", G_CALLBACK(launch_shortcut), NULL);
    gtk_box_pack_start(panel, button, FALSE, FALSE, 0);
}

static void show_shortcuts(GtkApplication *application, gpointer data)
{
    (void)data;
    if (gtk_application_get_windows(application))
        return;
    load_style();

    GtkWidget *window = gtk_application_window_new(application);
    gtk_widget_set_name(window, "desktop-shortcuts");
    GdkVisual *visual = gdk_screen_get_rgba_visual(gtk_widget_get_screen(window));
    if (visual)
        gtk_widget_set_visual(window, visual);
    gtk_layer_init_for_window(GTK_WINDOW(window));
    gtk_layer_set_layer(GTK_WINDOW(window), GTK_LAYER_SHELL_LAYER_BOTTOM);
    gtk_layer_set_anchor(GTK_WINDOW(window), GTK_LAYER_SHELL_EDGE_LEFT, TRUE);
    gtk_layer_set_anchor(GTK_WINDOW(window), GTK_LAYER_SHELL_EDGE_TOP, TRUE);
    gtk_layer_set_margin(GTK_WINDOW(window), GTK_LAYER_SHELL_EDGE_LEFT, 14);
    gtk_layer_set_margin(GTK_WINDOW(window), GTK_LAYER_SHELL_EDGE_TOP, 18);
    gtk_layer_set_keyboard_mode(GTK_WINDOW(window), GTK_LAYER_SHELL_KEYBOARD_MODE_NONE);

    GtkWidget *shortcuts = gtk_box_new(GTK_ORIENTATION_VERTICAL, 8);
    add_shortcut(GTK_BOX(shortcuts), "foot.desktop", "Terminal", "utilities-terminal-symbolic");
    add_shortcut(GTK_BOX(shortcuts), "org.kde.discover.desktop", "Discover", "plasmadiscover");
    gtk_container_add(GTK_CONTAINER(window), shortcuts);
    gtk_widget_show_all(window);
}

int main(int argc, char **argv)
{
    gboolean desktop = argc == 2 && strcmp(argv[1], "--desktop-shortcuts") == 0;
    g_autoptr(GtkApplication) application = gtk_application_new(
        desktop ? "dev.unkernel.DesktopShortcuts" : "dev.unkernel.AppMenu", G_APPLICATION_DEFAULT_FLAGS);
    g_signal_connect(application, "activate", desktop ? G_CALLBACK(show_shortcuts) : G_CALLBACK(show_menu), NULL);
    return g_application_run(G_APPLICATION(application), desktop ? 1 : argc, argv);
}
