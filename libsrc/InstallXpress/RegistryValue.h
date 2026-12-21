#pragma once

// Registry values as the Lua API (installx.RegGetValue / RegSetValue) reads and writes them.

#include <windows.h>
#include <algorithm>
#include <string>
#include <vector>

struct RegistryValue {
    enum Kind { Missing, Number, String, Unsupported };
    Kind kind = Missing;
    DWORD number = 0;      // REG_DWORD
    std::wstring text;     // REG_SZ, or REG_EXPAND_SZ as stored (unexpanded)
};

// Reads value `name` of an open key, of any length: REG_DWORD as a number; REG_SZ and REG_EXPAND_SZ
// (a service's ImagePath, the system PATH) as text, the latter unexpanded, as `reg query` shows it.
// Other types are Unsupported, an absent value Missing. An empty name reads the default value.
inline RegistryValue readRegistryValue(HKEY key, const std::wstring& name)
{
    RegistryValue result;
    std::vector<BYTE> data(1024 + sizeof(wchar_t));
    for (;;) {
        DWORD type = 0;
        // The spare wchar_t that RegQueryValueEx never writes keeps an unterminated string terminated.
        DWORD size = static_cast<DWORD>(data.size() - sizeof(wchar_t));
        LONG status = RegQueryValueExW(key, name.c_str(), nullptr, &type, data.data(), &size);
        if (status == ERROR_MORE_DATA) {
            data.assign(size + sizeof(wchar_t), 0);
            continue;  // the value grew in between: query its new size again
        }
        if (status != ERROR_SUCCESS)
            return result;
        switch (type) {
        case REG_DWORD:
            if (size < sizeof(DWORD)) {
                result.kind = RegistryValue::Unsupported;
                break;
            }
            result.kind = RegistryValue::Number;
            result.number = *reinterpret_cast<const DWORD*>(data.data());
            break;
        case REG_SZ:
        case REG_EXPAND_SZ: {
            data[size] = 0;
            data[size + 1] = 0;
            result.kind = RegistryValue::String;
            result.text = reinterpret_cast<const wchar_t*>(data.data());
            break;
        }
        default:
            result.kind = RegistryValue::Unsupported;
            break;
        }
        return result;
    }
}

// A value as installx.RegQueryValue reads it: unlike readRegistryValue(), it reports why a value
// could not be read (a key or value that is not there is ERROR_FILE_NOT_FOUND; anything else, such
// as ERROR_ACCESS_DENIED, means it may be there), keeps the type, and reads REG_MULTI_SZ (a
// service's Environment).
struct RegistryQuery {
    LONG status = ERROR_SUCCESS;        // ERROR_SUCCESS, or why the key or the value was not read
    bool keyOpened = false;             // false: opening the key failed, with status
    DWORD type = REG_NONE;
    DWORD number = 0;                   // REG_DWORD
    std::wstring text;                  // REG_SZ, REG_EXPAND_SZ (unexpanded)
    std::vector<std::wstring> strings;  // REG_MULTI_SZ, without the empty terminating string
};

// The strings of REG_MULTI_SZ data of `bytes` bytes: NUL-separated, ended by an empty string. Data
// that lacks the final terminators (written by hand) is read up to its end.
inline std::vector<std::wstring> splitRegistryMultiString(const wchar_t* data, size_t bytes)
{
    std::vector<std::wstring> strings;
    const size_t count = bytes / sizeof(wchar_t);
    size_t start = 0;
    for (size_t i = 0; i <= count; ++i) {
        if (i == count || data[i] == L'\0') {
            if (i == start) break;  // the empty string that ends the list
            strings.emplace_back(data + start, i - start);
            start = i + 1;
        }
    }
    return strings;
}

inline RegistryQuery queryRegistryValue(HKEY root, const std::wstring& path, const std::wstring& name)
{
    RegistryQuery result;
    HKEY key = nullptr;
    result.status = RegOpenKeyExW(root, path.c_str(), 0, KEY_QUERY_VALUE, &key);
    if (result.status != ERROR_SUCCESS) return result;
    result.keyOpened = true;
    std::vector<BYTE> data(1024 + 2 * sizeof(wchar_t));
    for (;;) {
        DWORD type = 0;
        // The two spare wchar_t that RegQueryValueEx never writes terminate unterminated strings.
        DWORD size = static_cast<DWORD>(data.size() - 2 * sizeof(wchar_t));
        LONG status = RegQueryValueExW(key, name.c_str(), nullptr, &type, data.data(), &size);
        if (status == ERROR_MORE_DATA) {
            data.assign(size + 2 * sizeof(wchar_t), 0);
            continue;  // the value grew in between: query its new size again
        }
        result.status = status;
        if (status != ERROR_SUCCESS) break;
        result.type = type;
        std::fill(data.begin() + size, data.end(), BYTE(0));
        switch (type) {
        case REG_DWORD:
            if (size >= sizeof(DWORD)) result.number = *reinterpret_cast<const DWORD*>(data.data());
            break;
        case REG_SZ:
        case REG_EXPAND_SZ:
            result.text = reinterpret_cast<const wchar_t*>(data.data());
            break;
        case REG_MULTI_SZ:
            result.strings = splitRegistryMultiString(reinterpret_cast<const wchar_t*>(data.data()), size);
            break;
        default:
            break;
        }
        break;
    }
    RegCloseKey(key);
    return result;
}

// Writes a string value with its terminator. A value that exists as REG_EXPAND_SZ stays
// REG_EXPAND_SZ: rewriting the system PATH as REG_SZ would leave its %SystemRoot% entries
// unexpanded. Anything else is written as REG_SZ.
inline LONG writeRegistryString(HKEY key, const std::wstring& name, const std::wstring& value)
{
    DWORD type = REG_SZ;
    DWORD existing = 0;
    if (RegQueryValueExW(key, name.c_str(), nullptr, &existing, nullptr, nullptr) == ERROR_SUCCESS
        && existing == REG_EXPAND_SZ)
        type = REG_EXPAND_SZ;
    return RegSetValueExW(key, name.c_str(), 0, type, reinterpret_cast<const BYTE*>(value.c_str()),
                          static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t)));
}

inline LONG writeRegistryDword(HKEY key, const std::wstring& name, DWORD value)
{
    return RegSetValueExW(key, name.c_str(), 0, REG_DWORD, reinterpret_cast<const BYTE*>(&value), sizeof(value));
}
