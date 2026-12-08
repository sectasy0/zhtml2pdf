#include <atk/atk.h>
#include <atk-bridge.h>

static AtkObject *root;

static AtkObject *get_root(void) {
    return root;
}

static void root_destroyed(gpointer data, GObject *object) {
    (void)object;
    *(gboolean *)data = TRUE;
}

int main(void) {
    g_setenv("NO_AT_BRIDGE", "0", TRUE);
    g_setenv("AT_SPI_BUS_ADDRESS", "unix:path=/proc/self/zhtml2pdf-no-bus", TRUE);
    g_setenv("DBUS_SESSION_BUS_ADDRESS", "unix:path=/proc/self/zhtml2pdf-no-bus", TRUE);

    AtkUtilClass *util = g_type_class_ref(ATK_TYPE_UTIL);
    AtkObject *(*original_get_root)(void) = util->get_root;
    util->get_root = get_root;
    root = g_object_new(ATK_TYPE_OBJECT, NULL);
    gboolean destroyed = FALSE;
    g_object_weak_ref(G_OBJECT(root), root_destroyed, &destroyed);

    for (int index = 0; index < 32; index++)
        g_assert_cmpint(atk_bridge_adaptor_init(NULL, NULL), ==, -1);
    
    g_clear_object(&root);

    util->get_root = original_get_root;

    g_type_class_unref(util);
    g_assert_true(destroyed);

    return 0;
}
