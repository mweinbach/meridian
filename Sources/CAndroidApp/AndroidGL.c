#ifdef __ANDROID__
#include "CAndroidApp.h"
#include <EGL/egl.h>
#include <android/log.h>
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>
#include <sys/system_properties.h>

struct MeridianGLSurface {
    EGLDisplay display;
    EGLSurface window;
    EGLContext context;
};

void meridian_gl_destroy(MeridianGLSurface *s) {
    if (!s) return;
    if (s->display != EGL_NO_DISPLAY) {
        eglMakeCurrent(s->display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        if (s->context != EGL_NO_CONTEXT) eglDestroyContext(s->display, s->context);
        if (s->window != EGL_NO_SURFACE) eglDestroySurface(s->display, s->window);
        eglTerminate(s->display);
    }
    free(s);
}

MeridianGLSurface *meridian_gl_create(ANativeWindow *window) {
    // An explicit diagnostic switch lets the same APK exercise the portable path.
    char renderer[PROP_VALUE_MAX] = {0};
    __system_property_get("debug.meridian.renderer", renderer);
    if (strcmp(renderer, "software") == 0) return NULL;
    MeridianGLSurface *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    EGLConfig config;
    EGLint count, format;
    const EGLint attributes[] = {
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT, EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE
    };
    const EGLint context[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
    s->display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    if (s->display == EGL_NO_DISPLAY || !eglInitialize(s->display, NULL, NULL) ||
        !eglChooseConfig(s->display, attributes, &config, 1, &count) || count == 0 ||
        !eglGetConfigAttrib(s->display, config, EGL_NATIVE_VISUAL_ID, &format)) goto fail;
    if (ANativeWindow_setBuffersGeometry(window, 0, 0, format) != 0) goto fail;
    s->window = eglCreateWindowSurface(s->display, config, window, NULL);
    if (s->window == EGL_NO_SURFACE) goto fail;
    s->context = eglCreateContext(s->display, config, EGL_NO_CONTEXT, context);
    if (s->context == EGL_NO_CONTEXT || !eglMakeCurrent(s->display, s->window, s->window, s->context)) goto fail;
    eglSwapInterval(s->display, 1);
    __android_log_print(ANDROID_LOG_INFO, "Meridian", "GL context %s / %s",
                        glGetString(GL_VERSION), glGetString(GL_RENDERER));
    return s;
fail:
    __android_log_print(ANDROID_LOG_WARN, "Meridian", "EGL setup failed (0x%x)", eglGetError());
    meridian_gl_destroy(s);
    return NULL;
}

int meridian_gl_swap(MeridianGLSurface *s) {
    return eglSwapBuffers(s->display, s->window) ? 0 : eglGetError();
}

int meridian_gl_size(MeridianGLSurface *s, int *width, int *height) {
    return eglQuerySurface(s->display, s->window, EGL_WIDTH, width) &&
           eglQuerySurface(s->display, s->window, EGL_HEIGHT, height);
}

void *meridian_gl_proc(const char *name) {
    void *address = dlsym(RTLD_DEFAULT, name);
    return address ? address : (void *)eglGetProcAddress(name);
}
#endif
