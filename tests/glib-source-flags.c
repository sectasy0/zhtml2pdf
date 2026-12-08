#include <glib.h>

typedef struct {
    GSource *source;
    gint running;
    gint iterations;
} Probe;

static gpointer check_source(gpointer data)
{
    Probe *probe = data;
    while (g_atomic_int_get(&probe->running)) {
        g_assert_false(g_source_is_destroyed(probe->source));
        g_atomic_int_inc(&probe->iterations);
    }
    return NULL;
}

static gboolean dispatch_source(gpointer data)
{
    int *dispatches = data;
    ++*dispatches;
    return G_SOURCE_CONTINUE;
}

int main(void)
{
    GMainContext *context = g_main_context_new();
    GSource *source = g_idle_source_new();
    int dispatches = 0;
    Probe probe = { source, 1, 0 };
    g_source_set_callback(source, dispatch_source, &dispatches, NULL);
    g_source_attach(source, context);
    GThread *thread = g_thread_new("source-observer", check_source, &probe);
    while (dispatches < 10000 || g_atomic_int_get(&probe.iterations) < 10000)
        g_main_context_iteration(context, FALSE);
    g_atomic_int_set(&probe.running, 0);
    g_thread_join(thread);
    g_source_destroy(source);
    g_assert_true(g_source_is_destroyed(source));
    g_source_unref(source);
    g_main_context_unref(context);
    return 0;
}
