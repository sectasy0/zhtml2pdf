#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <valgrind/memcheck.h>

static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t condition = PTHREAD_COND_INITIALIZER;
static int ready;
static int stop;
static _Thread_local volatile unsigned char marker;
static void *volatile discarded;
static void *volatile interior;

static void *worker(void *argument) {
    (void)argument;
    marker = 1;
    pthread_mutex_lock(&mutex);
    ready = 1;
    pthread_cond_signal(&condition);
    while (!stop) pthread_cond_wait(&condition, &mutex);
    pthread_mutex_unlock(&mutex);
    return NULL;
}

static __attribute__((noinline)) int lose_allocation(void) {
    discarded = malloc(37);
    if (discarded == NULL) {
        perror("malloc");
        return 1;
    }
    discarded = NULL;
    return 0;
}

static __attribute__((noinline)) int malformed_allocation(void) {
    uintptr_t *block = calloc(44, sizeof(uintptr_t));
    if (block == NULL) {
        perror("calloc");
        return 1;
    }
    block[0] = 20;
    block[4] = 1;
    interior = block + 2;
    return 0;
}

int main(int argc, char **argv) {
    if (!RUNNING_ON_VALGRIND || argc != 2) {
        fprintf(stderr, "Run under Valgrind with live, lost or malformed mode\n");
        return 1;
    }
    const int lost = strcmp(argv[1], "lost") == 0;
    const int malformed = strcmp(argv[1], "malformed") == 0;
    if (!lost && !malformed && strcmp(argv[1], "live") != 0) {
        fprintf(stderr, "Unknown ownership test mode: %s\n", argv[1]);
        return 1;
    }
    pthread_t thread;
    const int create_error = pthread_create(&thread, NULL, worker, NULL);
    if (create_error != 0) {
        fprintf(stderr, "pthread_create: %s\n", strerror(create_error));
        return 1;
    }
    pthread_mutex_lock(&mutex);
    while (!ready) pthread_cond_wait(&condition, &mutex);
    pthread_mutex_unlock(&mutex);
    if ((lost && lose_allocation()) || (malformed && malformed_allocation()))
        return 1;
    VALGRIND_DO_LEAK_CHECK;
    unsigned long leaked, possible, reachable, suppressed;
    VALGRIND_COUNT_LEAKS(leaked, possible, reachable, suppressed);
    pthread_mutex_lock(&mutex);
    stop = 1;
    pthread_cond_signal(&condition);
    pthread_mutex_unlock(&mutex);
    const int join_error = pthread_join(thread, NULL);
    if (join_error != 0) {
        fprintf(stderr, "pthread_join: %s\n", strerror(join_error));
        return 1;
    }
    if (leaked != (lost ? 37UL : 0UL)
        || possible != (malformed ? 44UL * sizeof(uintptr_t) : 0UL)
        || suppressed != 0) {
        fprintf(stderr, "Unexpected leaks: lost=%lu possible=%lu suppressed=%lu\n", leaked, possible, suppressed);
        return 1;
    }
    printf("TLS ownership: lost=%lu possible=%lu suppressed=%lu\n", leaked, possible, suppressed);
    return 0;
}
