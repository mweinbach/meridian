#define SDL_OPENGL_1_FUNCTION_TYPEDEFS
#include <SDL3/SDL.h>
#include <SDL3/SDL_opengl.h>

static const SDL_WindowFlags MeridianWindowFlags =
    SDL_WINDOW_OPENGL | SDL_WINDOW_RESIZABLE | SDL_WINDOW_HIGH_PIXEL_DENSITY;
static const SDL_WindowFlags MeridianSmokeFlags = SDL_WINDOW_OPENGL | SDL_WINDOW_HIDDEN;
static const SDL_AudioDeviceID MeridianPlayback = SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK;
