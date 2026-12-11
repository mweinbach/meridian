#pragma once

#ifdef __ANDROID__
#include <android_native_app_glue.h>
#include <android/asset_manager.h>
#include <aaudio/AAudio.h>
#include <GLES3/gl3.h>

typedef struct MeridianGLSurface MeridianGLSurface;
MeridianGLSurface *meridian_gl_create(ANativeWindow *window);
void meridian_gl_destroy(MeridianGLSurface *surface);
int meridian_gl_swap(MeridianGLSurface *surface);
int meridian_gl_size(MeridianGLSurface *surface, int *width, int *height);
void *meridian_gl_proc(const char *name);
#endif
