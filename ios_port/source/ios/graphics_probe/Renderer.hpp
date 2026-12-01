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
    unsigned long depthStencilChecks = 0;
    int configDepthBits = 0, configStencilBits = 0;
    int depthBits = 0, stencilBits = 0;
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
            EGL_DEPTH_SIZE, 24, EGL_STENCIL_SIZE, 8, EGL_SAMPLE_BUFFERS, 0, EGL_NONE
        };
        EGLConfig config = nullptr;
        EGLint count = 0;
        if (!eglChooseConfig(display_, configAttributes, &config, 1, &count) || count != 1)
            return failEGL("eglChooseConfig / ES3 RGBA8 D24S8");
        EGLint depth = 0, stencil = 0, samples = 0;
        if (!eglGetConfigAttrib(display_, config, EGL_DEPTH_SIZE, &depth) ||
            !eglGetConfigAttrib(display_, config, EGL_STENCIL_SIZE, &stencil) ||
            !eglGetConfigAttrib(display_, config, EGL_SAMPLE_BUFFERS, &samples))
            return failEGL("eglGetConfigAttrib / D24S8");
        configDepthBits = depth;
        configStencilBits = stencil;
        if (depth != 24 || stencil != 8 || samples != 0) {
            error = "A kiválasztott EGL-config nem mintavételezés nélküli D24S8.";
            return false;
        }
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
            "uniform float probeDepth;\n"
            "out vec2 uv;\n"
            "void main(){ uv=texcoord; gl_Position=vec4(position,probeDepth,1.0); }\n";
        const char *fragmentSource =
            "#version 300 es\n"
            "precision highp float;\n"
            "in vec2 uv; uniform sampler2D image; out vec4 color;\n"
            "uniform bool probeSolid; uniform vec4 probeColor;\n"
            "void main(){ color=probeSolid ? probeColor : texture(image,uv); }\n";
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
        depthUniform_ = glGetUniformLocation(program_, "probeDepth");
        solidUniform_ = glGetUniformLocation(program_, "probeSolid");
        colorUniform_ = glGetUniformLocation(program_, "probeColor");
        if (depthUniform_ < 0 || solidUniform_ < 0 || colorUniform_ < 0) {
            error = "A depth/stencil próba uniformjai hiányoznak.";
            return false;
        }
        glUniform1f(depthUniform_, 0.0f);
        glUniform1i(solidUniform_, GL_FALSE);
        glDisable(GL_DITHER);
        glDisable(GL_BLEND);
        glDisable(GL_DEPTH_TEST);
        glDisable(GL_STENCIL_TEST);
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
            if (!checkDepthStencil()) return false;
            // Restore the visible texture before swapping the tested default buffer.
            glClearColor(0.06f, 0.08f, 0.12f, 1.0f);
            glClear(GL_COLOR_BUFFER_BIT);
            glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
            if (!checkGL("Textúra visszaállítása D24S8 után")) return false;
            ++checks;
            ++depthStencilChecks;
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
        depthUniform_ = solidUniform_ = colorUniform_ = -1;
        width = height = 0;
    }

private:
    EGLDisplay display_ = EGL_NO_DISPLAY;
    EGLContext context_ = EGL_NO_CONTEXT;
    EGLSurface surface_ = EGL_NO_SURFACE;
    GLuint program_ = 0, vao_ = 0, vbo_ = 0, texture_ = 0;
    GLint depthUniform_ = -1, solidUniform_ = -1, colorUniform_ = -1;
    bool checkPending_ = true;
    bool checkDepthStencil() {
        // ES 3.0 4.1.4/4.1.5: absent buffers always pass. Query the actual
        // default attachments and also prove rejected fragments by RGBA.
        GLint drawBuffer = -1, readBuffer = -1, depthType = 0, stencilType = 0;
        glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &drawBuffer);
        glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &readBuffer);
        if (!checkGL("D24S8 framebuffer-kötés")) return false;
        if (drawBuffer != 0 || readBuffer != 0 ||
            glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
            error = "A D24S8-próba teljes alap-framebuffert igényel.";
            return false;
        }
        glGetFramebufferAttachmentParameteriv(GL_FRAMEBUFFER, GL_DEPTH,
            GL_FRAMEBUFFER_ATTACHMENT_OBJECT_TYPE, &depthType);
        glGetFramebufferAttachmentParameteriv(GL_FRAMEBUFFER, GL_STENCIL,
            GL_FRAMEBUFFER_ATTACHMENT_OBJECT_TYPE, &stencilType);
        if (!checkGL("D24S8 attachment jelenlét")) return false;
        if (depthType != GL_FRAMEBUFFER_DEFAULT || stencilType != GL_FRAMEBUFFER_DEFAULT) {
            error = "Hiányzó depth vagy stencil alap-attachment.";
            return false;
        }
        GLint depthSize = 0, stencilSize = 0;
        glGetFramebufferAttachmentParameteriv(GL_FRAMEBUFFER, GL_DEPTH,
            GL_FRAMEBUFFER_ATTACHMENT_DEPTH_SIZE, &depthSize);
        glGetFramebufferAttachmentParameteriv(GL_FRAMEBUFFER, GL_STENCIL,
            GL_FRAMEBUFFER_ATTACHMENT_STENCIL_SIZE, &stencilSize);
        glGetIntegerv(GL_DEPTH_BITS, &depthBits);
        glGetIntegerv(GL_STENCIL_BITS, &stencilBits);
        if (!checkGL("D24S8 attachment bitméret")) return false;
        if (depthBits != 24 || stencilBits != 8 || depthSize != 24 || stencilSize != 8) {
            error = "Az aktív GL-attachment nem D24S8.";
            return false;
        }
        // Renderer-owned state is restored on every path below.
        glUseProgram(program_);
        glBindVertexArray(vao_);
        glUniform1i(solidUniform_, GL_TRUE);
        glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
        glDisable(GL_SCISSOR_TEST);
        glDisable(GL_BLEND);
        glDepthRangef(0.0f, 1.0f);
        glDepthMask(GL_TRUE);
        glClearDepthf(1.0f);
        glStencilMask(0xff);
        glClearStencil(0);
        glClearColor(0, 0, 0, 1);
        glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT | GL_STENCIL_BUFFER_BIT);
        const bool passed = [this]() {
            glDisable(GL_STENCIL_TEST);
            glEnable(GL_DEPTH_TEST);
            glDepthFunc(GL_LESS);
            solidQuad(0.0f, 0, 1, 0); // window z=.5, written over cleared 1
            if (!expectCenter("depth közelebbi átengedés", 0, 255, 0)) return false;
            solidQuad(0.5f, 1, 0, 0); // .75 must be rejected against .5
            if (!expectCenter("depth távolabbi elutasítás", 0, 255, 0)) return false;
            solidQuad(-0.5f, 0, 0, 1); // .25 must now replace .5
            if (!expectCenter("depth új közelebbi átengedés", 0, 0, 255)) return false;
            glDisable(GL_DEPTH_TEST);
            glClear(GL_COLOR_BUFFER_BIT | GL_STENCIL_BUFFER_BIT);
            glEnable(GL_STENCIL_TEST);
            glStencilMask(0xff);
            glStencilFunc(GL_ALWAYS, 0x5a, 0xff);
            glStencilOp(GL_KEEP, GL_KEEP, GL_REPLACE);
            glColorMask(GL_FALSE, GL_FALSE, GL_FALSE, GL_FALSE);
            solidQuad(0.0f, 0, 0, 0); // rasterize the stencil reference
            glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
            glStencilMask(0);
            glStencilOp(GL_KEEP, GL_KEEP, GL_KEEP);
            glStencilFunc(GL_EQUAL, 0x5a, 0xff);
            solidQuad(0.0f, 1, 1, 0);
            if (!expectCenter("stencil egyező átengedés", 255, 255, 0)) return false;
            glStencilFunc(GL_EQUAL, 0xa5, 0xff);
            solidQuad(0.0f, 1, 0, 0);
            return expectCenter("stencil eltérő elutasítás", 255, 255, 0);
        }();
        glDisable(GL_DEPTH_TEST);
        glDisable(GL_STENCIL_TEST);
        glDepthFunc(GL_LESS);
        glDepthMask(GL_TRUE);
        glStencilMask(0xff);
        glStencilFunc(GL_ALWAYS, 0, 0xff);
        glStencilOp(GL_KEEP, GL_KEEP, GL_KEEP);
        glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
        glUniform1f(depthUniform_, 0.0f);
        glUniform1i(solidUniform_, GL_FALSE);
        glClearColor(0.06f, 0.08f, 0.12f, 1.0f);
        const bool restored = checkGL("D24S8 állapot-visszaállítás");
        return passed && restored;
    }
    void solidQuad(GLfloat depth, GLfloat red, GLfloat green, GLfloat blue) {
        glUniform1f(depthUniform_, depth);
        glUniform4f(colorUniform_, red, green, blue, 1.0f);
        glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    }
    bool expectCenter(const char *label, int red, int green, int blue) {
        GLubyte actual[4] = {};
        glReadPixels(width / 2, height / 2, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, actual);
        if (!checkGL(label)) return false;
        const int expected[4] = {red, green, blue, 255};
        for (int c = 0; c < 4; ++c) {
            const int delta = int(actual[c]) - expected[c];
            if (delta < -8 || delta > 8) {
                char text[256];
                std::snprintf(text, sizeof(text), "%s: RGBA=%u,%u,%u,%u", label,
                    actual[0], actual[1], actual[2], actual[3]);
                error = text;
                return false;
            }
        }
        return true;
    }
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
