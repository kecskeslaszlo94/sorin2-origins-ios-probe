// Own compile/link probe. No private wrapper code. Target executables are not run.
// Host-only memory testing disables device I/O; it cannot validate the Apple backend.
#define MA_NO_ENCODING
#define MA_NO_FLAC
#define MA_NO_GENERATION
#define MA_NO_RESOURCE_MANAGER
#define MA_NO_NODE_GRAPH
#define MA_NO_ENGINE
#define MA_NO_RUNTIME_LINKING
#if defined(ORIGINS_MINIAUDIO_HOST_MEMORY_TEST)
#define MA_NO_DEVICE_IO
#else
#if !defined(__APPLE__) || !defined(__OBJC__) || !defined(__aarch64__)
#error Expected Apple ARM64 Objective-C++
#endif
#include <TargetConditionals.h>
#if !TARGET_OS_IOS || TARGET_OS_MACCATALYST
#error Expected iOS device or iOS simulator
#endif
#define MA_ENABLE_ONLY_SPECIFIC_BACKENDS
#define MA_ENABLE_COREAUDIO
#endif

#if defined(ORIGINS_MINIAUDIO_LIBRARY) || defined(ORIGINS_MINIAUDIO_HOST_MEMORY_TEST)
#define MINIAUDIO_IMPLEMENTATION
#endif
#include "miniaudio.h"

static_assert(MA_VERSION_MAJOR == 0 && MA_VERSION_MINOR == 11 && MA_VERSION_REVISION == 22,
              "Expected pinned miniaudio 0.11.22");
#if !defined(ORIGINS_MINIAUDIO_HOST_MEMORY_TEST)
#if !defined(MA_HAS_COREAUDIO) || defined(MA_HAS_NULL) || defined(MA_HAS_AAUDIO) || defined(MA_HAS_OPENSL)
#error Expected CoreAudio only, without null or Android fallback
#endif
#if defined(ORIGINS_MINIAUDIO_LIBRARY) && (!defined(MA_APPLE_MOBILE) || defined(MA_APPLE_DESKTOP))
#error Expected actual mobile CoreAudio implementation
#endif
#endif

#if !defined(ORIGINS_MINIAUDIO_LIBRARY)
#include <cstring>

// Volatile references retain every API observed in the pinned Android callers.
#if !defined(ORIGINS_MINIAUDIO_HOST_MEMORY_TEST)
static auto volatile api_context_init = &ma_context_init;
static auto volatile api_context_uninit = &ma_context_uninit;
static auto volatile api_device_config_init = &ma_device_config_init;
static auto volatile api_device_init = &ma_device_init;
static auto volatile api_device_is_started = &ma_device_is_started;
static auto volatile api_device_start = &ma_device_start;
static auto volatile api_device_stop = &ma_device_stop;
static auto volatile api_device_uninit = &ma_device_uninit;
#endif
static auto volatile api_decoder_config_init = &ma_decoder_config_init;
static auto volatile api_decoder_init = &ma_decoder_init;
static auto volatile api_decoder_init_memory = &ma_decoder_init_memory;
static auto volatile api_decoder_read_pcm_frames = &ma_decoder_read_pcm_frames;
static auto volatile api_decoder_seek_to_pcm_frame = &ma_decoder_seek_to_pcm_frame;
static auto volatile api_decoder_uninit = &ma_decoder_uninit;
static auto volatile api_pcm_rb_init = &ma_pcm_rb_init;
static auto volatile api_pcm_rb_acquire_read = &ma_pcm_rb_acquire_read;
static auto volatile api_pcm_rb_acquire_write = &ma_pcm_rb_acquire_write;
static auto volatile api_pcm_rb_commit_read = &ma_pcm_rb_commit_read;
static auto volatile api_pcm_rb_commit_write = &ma_pcm_rb_commit_write;
static auto volatile api_pcm_rb_available_read = &ma_pcm_rb_available_read;
static auto volatile api_pcm_rb_available_write = &ma_pcm_rb_available_write;
static auto volatile api_pcm_rb_reset = &ma_pcm_rb_reset;
static auto volatile api_pcm_rb_uninit = &ma_pcm_rb_uninit;

static int memory_smoke()
{
    // Own 48-byte PCM WAV: mono, 8000 Hz, two signed 16-bit samples.
    static const unsigned char wav[] = {
        'R','I','F','F',40,0,0,0,'W','A','V','E','f','m','t',' ',
        16,0,0,0,1,0,1,0,0x40,0x1f,0,0,0x80,0x3e,0,0,2,0,16,0,
        'd','a','t','a',4,0,0,0,0,0,0xff,0x7f
    };
    ma_decoder decoder;
    ma_decoder_config config = ma_decoder_config_init(ma_format_s16, 1, 8000);
    if (ma_decoder_init_memory(wav, sizeof(wav), &config, &decoder) != MA_SUCCESS) return 1;
    ma_int16 samples[2] = {-1, -1};
    ma_uint64 count = 0;
    int result = 0;
    if (ma_decoder_read_pcm_frames(&decoder, samples, 2, &count) != MA_SUCCESS ||
        count != 2 || samples[0] != 0 || samples[1] != 32767) result = 2;
    if (!result && ma_decoder_seek_to_pcm_frame(&decoder, 1) != MA_SUCCESS) result = 3;
    if (!result && (ma_decoder_read_pcm_frames(&decoder, samples, 1, &count) != MA_SUCCESS ||
        count != 1 || samples[0] != 32767)) result = 4;
    if (ma_decoder_uninit(&decoder) != MA_SUCCESS && !result) result = 5;
    if (result) return result;

    ma_pcm_rb rb;
    if (ma_pcm_rb_init(ma_format_s16, 1, 4, nullptr, nullptr, &rb) != MA_SUCCESS) return 6;
    ma_uint32 frames = 2;
    void *buffer = nullptr;
    const ma_int16 expected[2] = {123, -456};
    if (ma_pcm_rb_acquire_write(&rb, &frames, &buffer) != MA_SUCCESS || frames != 2) result = 7;
    if (!result) {
        std::memcpy(buffer, expected, sizeof(expected));
        if (ma_pcm_rb_commit_write(&rb, frames) != MA_SUCCESS || ma_pcm_rb_available_read(&rb) != 2) result = 8;
    }
    frames = 2;
    if (!result && (ma_pcm_rb_acquire_read(&rb, &frames, &buffer) != MA_SUCCESS || frames != 2)) result = 9;
    if (!result && (std::memcmp(buffer, expected, sizeof(expected)) != 0 ||
        ma_pcm_rb_commit_read(&rb, frames) != MA_SUCCESS)) result = 10;
    ma_pcm_rb_reset(&rb);
    if (!result && (ma_pcm_rb_available_read(&rb) != 0 || ma_pcm_rb_available_write(&rb) != 4)) result = 11;
    ma_pcm_rb_uninit(&rb);
    return result;
}

int main()
{
#if !defined(ORIGINS_MINIAUDIO_HOST_MEMORY_TEST)
    if (!api_context_init || !api_context_uninit || !api_device_config_init || !api_device_init ||
        !api_device_is_started || !api_device_start || !api_device_stop || !api_device_uninit) return 20;
#endif
    if (!api_decoder_config_init || !api_decoder_init || !api_decoder_init_memory ||
        !api_decoder_read_pcm_frames || !api_decoder_seek_to_pcm_frame || !api_decoder_uninit ||
        !api_pcm_rb_init || !api_pcm_rb_acquire_read || !api_pcm_rb_acquire_write ||
        !api_pcm_rb_commit_read || !api_pcm_rb_commit_write || !api_pcm_rb_available_read ||
        !api_pcm_rb_available_write || !api_pcm_rb_reset || !api_pcm_rb_uninit) return 21;
    return memory_smoke();
}
#endif
