// SPDX-License-Identifier: BSD-3-Clause
// SPDX-FileCopyrightText: 2026 MultiISA-gnu-lfs Contributors
// C++ 异常 / RAII / RTTI 冒烟示例：验证 libstdc++ 与 DWARF unwind 链路。
#include <cstdio>
#include <stdexcept>
#include <string>

struct Guard {
    const char *name;
    explicit Guard(const char *n) : name(n) {}
    ~Guard() { std::printf("guard:%s\n", name); }
};

static int run_case(bool should_throw) {
    Guard outer("outer");
    try {
        Guard inner("inner");
        if (should_throw) {
            throw std::runtime_error("linx-eh");
        }
        return 1;
    } catch (const std::exception &e) {
        std::printf("caught:%s\n", e.what());
        return 0;
    }
}

int main() {
    std::string tag = "linx";
    std::printf("tag:%s\n", tag.c_str());
    int a = run_case(true);
    int b = run_case(false);
    if (a != 0 || b != 1) {
        std::printf("FAILED\n");
        return 1;
    }
    std::printf("OK\n");
    return 0;
}
