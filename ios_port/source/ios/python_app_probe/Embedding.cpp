#include "Embedding.hpp"
#include <Python.h>
#include <frameobject.h>
#include <traceback.h>
#include <cstdio>
#include <cstring>
#include <vector>
#include <cstdlib>
#include <limits.h>
#include <sys/stat.h>
#include <unistd.h>

#ifndef ORIGINS_PYTHON_BASE7
#define ORIGINS_PYTHON_BASE7 0
#endif
#if ORIGINS_PYTHON_BASE7 != 0 && ORIGINS_PYTHON_BASE7 != 1
#error ORIGINS_PYTHON_BASE7 must be 0 or 1
#endif
#ifndef ORIGINS_PYTHON_GAME_BOOT
#define ORIGINS_PYTHON_GAME_BOOT 0
#endif
#if ORIGINS_PYTHON_GAME_BOOT != 0 && ORIGINS_PYTHON_GAME_BOOT != 1
#error ORIGINS_PYTHON_GAME_BOOT must be 0 or 1
#endif
#if ORIGINS_PYTHON_GAME_BOOT && !ORIGINS_PYTHON_BASE7
#error game_boot requires all base7 checks
#endif

namespace {
const char *const moduleSet = ORIGINS_PYTHON_GAME_BOOT ? "game_boot" : (ORIGINS_PYTHON_BASE7 ? "base7" : "core");
// CPython 2.7 stores these char pointers. Keep their buffers for process life.
std::vector<char> homeStorage;
std::vector<char> programStorage;
bool attempted = false;
unsigned bridgeCalls = 0;

PyObject *EchoUnicode(PyObject *, PyObject *args) {
    PyObject *value = nullptr;
    if (!PyArg_ParseTuple(args, "U:echo_unicode", &value)) return nullptr;
    ++bridgeCalls;
    Py_INCREF(value);
    return value;
}
PyObject *Add(PyObject *, PyObject *args) {
    long a = 0, b = 0;
    if (!PyArg_ParseTuple(args, "ll:add", &a, &b)) return nullptr;
    // The smoke uses small operands. Avoid introducing unchecked C++ overflow.
    if (a < -1000 || a > 1000 || b < -1000 || b > 1000) {
        PyErr_SetString(PyExc_ValueError, "Probe operands must be between -1000 and 1000");
        return nullptr;
    }
    ++bridgeCalls;
    return PyInt_FromLong(a + b);
}
PyMethodDef methods[] = {
    {"echo_unicode", EchoUnicode, METH_VARARGS, "Return the same Unicode through C++."},
    {"add", Add, METH_VARARGS, "Add two bounded integers in C++."},
    {nullptr, nullptr, 0, nullptr}
};

std::string Text(PyObject *object) {
    if (!object) return "<nincs>";
    PyObject *bytes = PyUnicode_Check(object) ? PyUnicode_AsUTF8String(object) : PyObject_Str(object);
    if (!bytes) { PyErr_Clear(); return "<nem formázható>"; }
    char *data = nullptr;
    Py_ssize_t size = 0;
    std::string result;
    if (PyString_AsStringAndSize(bytes, &data, &size) == 0)
        result.assign(data, static_cast<size_t>(size));
    else { PyErr_Clear(); result = "<nem szöveg>"; }
    Py_DECREF(bytes);
    return result;
}

std::string FetchException() {
    PyObject *type = nullptr, *value = nullptr, *trace = nullptr;
    PyErr_Fetch(&type, &value, &trace);
    PyErr_NormalizeException(&type, &value, &trace);
    std::string text = Text(type) + ": " + Text(value);
    if (trace && PyTraceBack_Check(trace)) {
        unsigned frames = 0;
        for (PyTracebackObject *tb = reinterpret_cast<PyTracebackObject *>(trace);
             tb && frames < 32; tb = tb->tb_next, ++frames) {
            char line[48];
            std::snprintf(line, sizeof(line), ":%d ", tb->tb_lineno);
            text += "\n  " + Text(tb->tb_frame->f_code->co_filename) + line +
                    Text(tb->tb_frame->f_code->co_name);
        }
    }
    Py_XDECREF(type); Py_XDECREF(value); Py_XDECREF(trace);
    PyErr_Clear();
    return text;
}

bool BundlePath(const std::string &path, const std::string &home) {
    return !path.empty() && path[0] == '/' &&
           (path == home || path.compare(0, home.size() + 1, home + "/") == 0) &&
           path.find("/../") == std::string::npos &&
           !(path.size() >= 3 && path.compare(path.size() - 3, 3, "/..") == 0);
}

bool CheckInitialPath(const char *raw, const std::string &home, std::string &details) {
    if (!raw) return false;
    std::string paths(raw);
    size_t start = 0;
    while (true) {
        size_t end = paths.find(':', start);
        std::string path = paths.substr(start, end == std::string::npos ? end : end - start);
        if (!BundlePath(path, home)) {
            details = "Init előtti sys.path kilépne a csomagból: " + path;
            return false;
        }
        if (end == std::string::npos) break;
        start = end + 1;
    }
    return true;
}
#if ORIGINS_PYTHON_GAME_BOOT
bool ApprovedTemporaryDirectory(std::string &path, std::string &details) {
    const char *home = std::getenv("HOME"), *temporary = std::getenv("TMPDIR");
    char realHome[PATH_MAX], realTemporary[PATH_MAX];
    struct stat status;
    if (!home || !temporary || !realpath(home, realHome) || !realpath(temporary, realTemporary) ||
        std::strcmp(realHome, realTemporary) == 0 || !BundlePath(realTemporary, realHome) ||
        stat(realTemporary, &status) != 0 || !S_ISDIR(status.st_mode) ||
        access(realTemporary, W_OK | X_OK) != 0) {
        details = "Nincs igazolt, írható appkonténeren belüli temp könyvtár.";
        return false;
    }
    path = realTemporary;
    return true;
}
#endif
} // namespace

PyMODINIT_FUNC initorigins_probe(void) {
    Py_InitModule3("origins_probe", methods, "Own isolated iOS embedding smoke bridge.");
}

PythonProbeResult RunPythonProbe(const std::string &home, const std::string &program) {
    PythonProbeResult result;
    if (attempted || Py_IsInitialized()) {
        result.details = "Ebben a folyamatban már volt Python-próba; indítsd újra az appot.";
        return result;
    }
    attempted = true;
    if (home.empty() || home[0] != '/' || home.find(':') != std::string::npos) {
        result.details = "Érvénytelen csomagon belüli PythonHome.";
        return result;
    }
#if ORIGINS_PYTHON_GAME_BOOT
    std::string temporaryDirectory;
    if (!ApprovedTemporaryDirectory(temporaryDirectory, result.details)) return result;
#endif
    homeStorage.assign(home.begin(), home.end()); homeStorage.push_back('\0');
    programStorage.assign(program.begin(), program.end()); programStorage.push_back('\0');
    Py_NoSiteFlag = 1;
    Py_IgnoreEnvironmentFlag = 1;
    Py_DontWriteBytecodeFlag = 1;
    Py_FrozenFlag = 1; // Suppress getpath warnings only; not a path-isolation API.
    Py_SetPythonHome(homeStorage.data());
    Py_SetProgramName(programStorage.data());
    if (PyImport_AppendInittab("origins_probe", initorigins_probe) != 0) {
        result.details = "A saját C++ modul regisztrációja nem sikerült.";
        return result;
    }
    if (!CheckInitialPath(Py_GetPath(), home, result.details)) return result;
    // Fatal errors inside Py_InitializeEx cannot be recovered as Python exceptions.
    Py_InitializeEx(0); // Do not install Python signal handlers in the UIKit app.
    if (!Py_IsInitialized()) {
        result.details = "Py_InitializeEx nem hozott létre interpretert.";
        return result;
    }
    const std::string restricted = home + "/lib/python2.7:" + home + "/probe";
    std::vector<char> restrictedStorage(restricted.begin(), restricted.end());
    restrictedStorage.push_back('\0');
    PySys_SetPath(restrictedStorage.data()); // Python 2 API, after initialization.
    bool ok = !PyErr_Occurred();
    PyObject *module = nullptr;
    PyObject *summary = nullptr;
    if (ok && std::strncmp(Py_GetVersion(), "2.7.18", 6) != 0) {
        PyErr_SetString(PyExc_RuntimeError, "The linked interpreter is not Python 2.7.18");
        ok = false;
    }
    if (ok) {
        PyObject *mode = PyString_FromString(moduleSet);
        ok = mode && PySys_SetObject("_origins_probe_module_set", mode) == 0;
        Py_XDECREF(mode);
    }
#if ORIGINS_PYTHON_GAME_BOOT
    if (ok) {
        PyObject *temporary = PyString_FromString(temporaryDirectory.c_str());
        ok = temporary && PySys_SetObject("_origins_probe_temp_dir", temporary) == 0;
        Py_XDECREF(temporary);
    }
#endif
    if (ok) { module = PyImport_ImportModule("probe_smoke"); ok = module != nullptr; }
    if (ok) { summary = PyObject_GetAttrString(module, "RESULT"); ok = summary != nullptr; }
    if (ok && (!PyDict_Check(summary) || bridgeCalls != 2)) {
        PyErr_SetString(PyExc_AssertionError, "Missing smoke result or C++ bridge calls");
        ok = false;
    }
    if (ok) {
        PyObject *passed = PyDict_GetItemString(summary, "passed"); // Borrowed.
        ok = passed && PyObject_IsTrue(passed) == 1;
        if (!ok) PyErr_SetString(PyExc_AssertionError, "Smoke result did not report success");
    }
    if (ok) {
        PyObject *mode = PyDict_GetItemString(summary, "module_set"); // Borrowed.
        ok = mode && PyString_Check(mode) &&
             std::strcmp(PyString_AS_STRING(mode), moduleSet) == 0;
        if (!ok) PyErr_SetString(PyExc_AssertionError, "Smoke module set differs from compiled requirement");
    }
#if ORIGINS_PYTHON_BASE7
    if (ok && PyDict_GetItemString(summary, "base7_passed") != Py_True) {
        PyErr_SetString(PyExc_AssertionError, "All seven native module checks are required");
        ok = false;
    }
#endif
#if ORIGINS_PYTHON_GAME_BOOT
    if (ok && PyDict_GetItemString(summary, "game_boot_passed") != Py_True) {
        PyErr_SetString(PyExc_AssertionError, "All game_boot wrapper and sandbox checks are required");
        ok = false;
    }
    if (ok && PyDict_GetItemString(summary, "gameplay_passed") != Py_True) {
        PyErr_SetString(PyExc_AssertionError, "operator/datetime and real C-locale fallback checks are required");
        ok = false;
    }
#endif
    if (ok) {
        result.details = "CPython 2.7.18: init + sys/codecs/encodings + C++ hívás + Unicode körút PASS.\n";
#if ORIGINS_PYTHON_BASE7
        result.details += "Hét natív modul közvetlen API-ellenőrzése PASS.\n";
#endif
#if ORIGINS_PYTHON_GAME_BOOT
        result.details += "Hash/idő/random/io/sandbox-temp és operator/datetime/C-locale próba PASS.\n";
#endif
        result.details += Text(summary);
    } else result.details = "Python-hiba:\n" + FetchException();
    Py_XDECREF(summary); Py_XDECREF(module);
    Py_Finalize();
    if (Py_IsInitialized()) {
        result.details += "\nHIBA: Py_Finalize után inicializált állapot maradt.";
        ok = false;
    } else result.details += "\nPy_Finalize visszatért; az interpreter leállt.";
    result.passed = ok;
    return result;
}
