#pragma once

// Own probe code. API declarations come from the pinned ANGLE headers only.
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <EGL/eglext_angle.h>
#include <GLES3/gl3.h>
#include <algorithm>
#include <cstdio>
#include <string>

class ProbeRenderer {
public:
    std::string error;
    std::string renderer;
    std::string version;
    unsigned long frames = 0;
    unsigned long checks = 0;
    int width = 0;
    int height = 0;
    bool ready() const { return context_ != EGL_NO_CONTEXT; }
    ~ProbeRenderer() { shutdown(); }

    bool initialize(void *nativeLayer) {
        shutdown();
        error.clear();
        const char *extensions = eglQueryString(EGL_NO_DISPLAY, EGL_EXTENSIONS);
        if (!hasExtension(extensions, "EGL_ANGLE_platform_angle") ||
            !hasExtension(extensions, "EGL_ANGLE_platform_angle_metal")) {
            error = "A rögzített ANGLE Metal platformkiterjesztés nem érhető el.";
            return false;
        }
        const EGLAttrib displayAttributes[] = {
            EGL_PLATFORM_ANGLE_TYPE_ANGLE, EGL_PLATFORM_ANGLE_TYPE_METAL_ANGLE, EGL_NONE
        };
        display_ = eglGetPlatformDisplay(EGL_PLATFORM_ANGLE_ANGLE, nullptr,
                                         displayAttributes);
        if (display_ == EGL_NO_DISPLAY || !eglInitialize(display_, nullptr, nullptr))
            return failEGL("eglInitialize / Metal display");
        if (!eglBindAPI(EGL_OPENGL_ES_API)) return failEGL("eglBindAPI");
        const EGLint configAttributes[] = {
            EGL_SURFACE_TYPE, EGL_WINDOW_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
            EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
            EGL_DEPTH_SIZE, 0, EGL_STENCIL_SIZE, 0, EGL_SAMPLE_BUFFERS, 0, EGL_NONE
        };
        EGLConfig config = nullptr;
        EGLint count = 0;
        if (!eglChooseConfig(display_, configAttributes, &config, 1, &count) || count != 1)
            return failEGL("eglChooseConfig / ES3 RGBA8");
        const EGLint contextAttributes[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
        context_ = eglCreateContext(display_, config, EGL_NO_CONTEXT, contextAttributes);
        if (context_ == EGL_NO_CONTEXT) return failEGL("eglCreateContext / ES3");
        surface_ = eglCreateWindowSurface(display_, config,
                       reinterpret_cast<EGLNativeWindowType>(nativeLayer), nullptr);
        if (surface_ == EGL_NO_SURFACE) return failEGL("eglCreateWindowSurface");
        if (!eglMakeCurrent(display_, surface_, surface_, context_))
            return failEGL("eglMakeCurrent");
        if (!eglSwapInterval(display_, 1)) return failEGL("eglSwapInterval");
        const GLubyte *r = glGetString(GL_RENDERER);
        const GLubyte *v = glGetString(GL_VERSION);
        if (!r || !v) return failGL("glGetString");
        renderer = reinterpret_cast<const char *>(r);
        version = reinterpret_cast<const char *>(v);
        GLint major = 0;
        glGetIntegerv(GL_MAJOR_VERSION, &major);
        if (major < 3) { error = "A létrejött context nem ES3."; return false; }

        const char *vertexSource =
            "#version 300 es\n"
            "layout(location=0) in vec2 position;\n"
            "layout(location=1) in vec2 texcoord;\n"
            "out vec2 uv;\n"
            "void main(){ uv=texcoord; gl_Position=vec4(position,0.0,1.0); }\n";
        const char *fragmentSource =
            "#version 300 es\n"
            "precision highp float;\n"
            "in vec2 uv; uniform sampler2D image; out vec4 color;\n"
            "void main(){ color=texture(image,uv); }\n";
        GLuint vertex = compile(GL_VERTEX_SHADER, vertexSource);
        if (!vertex) return false;
        GLuint fragment = compile(GL_FRAGMENT_SHADER, fragmentSource);
        if (!fragment) { glDeleteShader(vertex); return false; }
        program_ = glCreateProgram();
        glAttachShader(program_, vertex);
        glAttachShader(program_, fragment);
        glLinkProgram(program_);
        glDeleteShader(vertex);
        glDeleteShader(fragment);
        GLint linked = GL_FALSE;
        glGetProgramiv(program_, GL_LINK_STATUS, &linked);
        if (!linked) {
            char log[2048] = {};
            glGetProgramInfoLog(program_, sizeof(log), nullptr, log);
            error = std::string("GLSL link: ") + log;
            return false;
        }
        const GLfloat vertices[] = {
            -0.8f, -0.8f, 0.0f, 0.0f,  0.8f, -0.8f, 1.0f, 0.0f,
            -0.8f,  0.8f, 0.0f, 1.0f,  0.8f,  0.8f, 1.0f, 1.0f
        };
        glGenVertexArrays(1, &vao_);
        glBindVertexArray(vao_);
        glGenBuffers(1, &vbo_);
        glBindBuffer(GL_ARRAY_BUFFER, vbo_);
        glBufferData(GL_ARRAY_BUFFER, sizeof(vertices), vertices, GL_STATIC_DRAW);
        glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 4 * sizeof(GLfloat), nullptr);
        glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 4 * sizeof(GLfloat),
                              reinterpret_cast<void *>(2 * sizeof(GLfloat)));
        glEnableVertexAttribArray(0);
        glEnableVertexAttribArray(1);
        // Bottom row: red, green. Top row: blue, yellow. No image/asset input.
        const GLubyte pixels[] = {
            255, 0, 0, 255, 0, 255, 0, 255,
            0, 0, 255, 255, 255, 255, 0, 255
        };
        glGenTextures(1, &texture_);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, texture_);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, 2, 2, 0, GL_RGBA, GL_UNSIGNED_BYTE, pixels);
        glUseProgram(program_);
        GLint sampler = glGetUniformLocation(program_, "image");
        if (sampler < 0) { error = "A textúra uniform nem található."; return false; }
        glUniform1i(sampler, 0);
        glDisable(GL_DITHER);
        glDisable(GL_BLEND);
        glDisable(GL_DEPTH_TEST);
        glPixelStorei(GL_PACK_ALIGNMENT, 1);
        checkPending_ = true;
        return checkGL("ES3 erőforrások");
    }

    bool draw() {
        EGLint w = 0, h = 0;
        if (!eglQuerySurface(display_, surface_, EGL_WIDTH, &w) ||
            !eglQuerySurface(display_, surface_, EGL_HEIGHT, &h))
            return failEGL("eglQuerySurface");
        if (w < 8 || h < 8) { error = "A rajzfelület mérete túl kicsi."; return false; }
        if (width != w || height != h) { width = w; height = h; checkPending_ = true; }
        glViewport(0, 0, w, h);
        glClearColor(0.06f, 0.08f, 0.12f, 1.0f);
        glClear(GL_COLOR_BUFFER_BIT);
        glUseProgram(program_);
        glBindVertexArray(vao_);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, texture_);
        glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
        if (!checkGL("Textúra rajzolás")) return false;
        if (checkPending_) {
            const GLubyte expected[4][4] = {
                {255, 0, 0, 255}, {0, 255, 0, 255},
                {0, 0, 255, 255}, {255, 255, 0, 255}
            };
            for (int i = 0; i < 4; ++i) {
                GLubyte actual[4] = {};
                GLint x = (i % 2 == 0) ? w * 3 / 10 : w * 7 / 10;
                GLint y = (i < 2) ? h * 3 / 10 : h * 7 / 10;
                glReadPixels(x, y, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, actual);
                if (!checkGL("glReadPixels")) return false;
                for (int channel = 0; channel < 4; ++channel) {
                    int delta = int(actual[channel]) - int(expected[i][channel]);
                    if (delta < -8 || delta > 8) {
                        char details[256];
                        std::snprintf(details, sizeof(details),
                            "Pixelhiba: minta=%d RGBA=%u,%u,%u,%u", i,
                            actual[0], actual[1], actual[2], actual[3]);
                        error = details;
                        return false;
                    }
                }
            }
            ++checks;
            checkPending_ = false;
        }
        if (!eglSwapBuffers(display_, surface_)) return failEGL("eglSwapBuffers");
        ++frames;
        return true;
    }

    void requestCheck() { checkPending_ = true; }

    void shutdown() {
        if (display_ == EGL_NO_DISPLAY) return;
        if (context_ != EGL_NO_CONTEXT && surface_ != EGL_NO_SURFACE &&
            eglMakeCurrent(display_, surface_, surface_, context_)) {
            glFinish();
            if (texture_) glDeleteTextures(1, &texture_);
            if (vbo_) glDeleteBuffers(1, &vbo_);
            if (vao_) glDeleteVertexArrays(1, &vao_);
            if (program_) glDeleteProgram(program_);
        }
        eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        if (surface_ != EGL_NO_SURFACE) eglDestroySurface(display_, surface_);
        if (context_ != EGL_NO_CONTEXT) eglDestroyContext(display_, context_);
        eglTerminate(display_);
        eglReleaseThread();
        display_ = EGL_NO_DISPLAY;
        surface_ = EGL_NO_SURFACE;
        context_ = EGL_NO_CONTEXT;
        program_ = vao_ = vbo_ = texture_ = 0;
        width = height = 0;
    }

private:
    EGLDisplay display_ = EGL_NO_DISPLAY;
    EGLContext context_ = EGL_NO_CONTEXT;
    EGLSurface surface_ = EGL_NO_SURFACE;
    GLuint program_ = 0, vao_ = 0, vbo_ = 0, texture_ = 0;
    bool checkPending_ = true;
    static bool hasExtension(const char *list, const char *name) {
        if (!list) return false;
        const std::string padded = std::string(" ") + list + " ";
        return padded.find(std::string(" ") + name + " ") != std::string::npos;
    }
    bool failEGL(const char *operation) {
        char text[256];
        std::snprintf(text, sizeof(text), "%s: EGL hiba 0x%04x", operation, eglGetError());
        error = text;
        return false;
    }
    bool failGL(const char *operation) {
        char text[256];
        std::snprintf(text, sizeof(text), "%s: GL hiba 0x%04x", operation, glGetError());
        error = text;
        return false;
    }
    bool checkGL(const char *operation) {
        GLenum code = glGetError();
        if (code == GL_NO_ERROR) return true;
        char text[256];
        std::snprintf(text, sizeof(text), "%s: GL hiba 0x%04x", operation, code);
        error = text;
        return false;
    }
    GLuint compile(GLenum type, const char *source) {
        GLuint shader = glCreateShader(type);
        glShaderSource(shader, 1, &source, nullptr);
        glCompileShader(shader);
        GLint compiled = GL_FALSE;
        glGetShaderiv(shader, GL_COMPILE_STATUS, &compiled);
        if (!compiled) {
            char log[2048] = {};
            glGetShaderInfoLog(shader, sizeof(log), nullptr, log);
            error = std::string("GLSL fordítás: ") + log;
            glDeleteShader(shader);
            return 0;
        }
        return shader;
    }
};
