// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include <string>
#include <string_view>

namespace framelift {
bool redactLogLine(std::string_view line, std::string& out);

class LogRedactor {
public:
    bool redact(std::string_view line, std::string& out);
private:
    bool afterIntro_ = false;
};
}
