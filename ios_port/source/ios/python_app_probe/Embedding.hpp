#pragma once
#include <string>

struct PythonProbeResult {
    bool passed = false;
    std::string details;
};

// One interpreter attempt per app process, on the UIKit main thread.
PythonProbeResult RunPythonProbe(const std::string &home, const std::string &program);
