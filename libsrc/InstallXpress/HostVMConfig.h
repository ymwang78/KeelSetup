#pragma once
#include <windows.h>
#include <shlwapi.h>
#include <xmllite.h>
#include <atlbase.h>
#include <string>
#include <vector>
#include <utility>
#pragma comment(lib, "xmllite.lib")
#pragma comment(lib, "shlwapi.lib")

// Read only direct subvm_info children. XML comments never count as active declarations.
inline bool readHostVMSubvmNames(const std::wstring& path, const wchar_t* expectedRoot,
                                std::vector<std::wstring>& names)
{
    names.clear();
    CComPtr<IStream> stream;
    if (FAILED(SHCreateStreamOnFileEx(path.c_str(), STGM_READ | STGM_SHARE_DENY_WRITE,
                                    FILE_ATTRIBUTE_NORMAL, FALSE, nullptr, &stream))) return false;
    CComPtr<IXmlReader> reader;
    if (FAILED(CreateXmlReader(__uuidof(IXmlReader), reinterpret_cast<void**>(&reader), nullptr)) ||
        FAILED(reader->SetProperty(XmlReaderProperty_DtdProcessing, DtdProcessing_Prohibit)) ||
        FAILED(reader->SetInput(stream))) return false;
    bool foundRoot = false;
    XmlNodeType type;
    HRESULT result;
    while ((result = reader->Read(&type)) == S_OK) {
        if (type != XmlNodeType_Element) continue;
        UINT depth = 0;
        const wchar_t* tag = nullptr;
        if (FAILED(reader->GetDepth(&depth)) || FAILED(reader->GetQualifiedName(&tag, nullptr))) return false;
        if (depth == 0) {
            if (wcscmp(tag, expectedRoot) != 0) return false;
            foundRoot = true;
        } else if (depth == 1 && wcscmp(tag, L"subvm_info") == 0) {
            if (reader->MoveToAttributeByName(L"vmname", nullptr) != S_OK) return false;
            const wchar_t* value = nullptr;
            if (FAILED(reader->GetValue(&value, nullptr)) || !value || !*value) return false;
            names.emplace_back(value);
            if (FAILED(reader->MoveToElement())) return false;
        }
    }
    return result == S_FALSE && foundRoot;
}

// Read vmname and vmtype of every active direct subvm_info child, in order (vmtype is empty when the
// element has none). Same rules as readHostVMSubvmNames: a subvm_info without vmname fails the read,
// and XML comments never count as active declarations.
inline bool readHostVMSubvmTypes(const std::wstring& path, const wchar_t* expectedRoot,
                                 std::vector<std::pair<std::wstring, std::wstring>>& subvms)
{
    subvms.clear();
    CComPtr<IStream> stream;
    if (FAILED(SHCreateStreamOnFileEx(path.c_str(), STGM_READ | STGM_SHARE_DENY_WRITE,
                                    FILE_ATTRIBUTE_NORMAL, FALSE, nullptr, &stream))) return false;
    CComPtr<IXmlReader> reader;
    if (FAILED(CreateXmlReader(__uuidof(IXmlReader), reinterpret_cast<void**>(&reader), nullptr)) ||
        FAILED(reader->SetProperty(XmlReaderProperty_DtdProcessing, DtdProcessing_Prohibit)) ||
        FAILED(reader->SetInput(stream))) return false;
    bool foundRoot = false;
    XmlNodeType type;
    HRESULT result;
    while ((result = reader->Read(&type)) == S_OK) {
        if (type != XmlNodeType_Element) continue;
        UINT depth = 0;
        const wchar_t* tag = nullptr;
        if (FAILED(reader->GetDepth(&depth)) || FAILED(reader->GetQualifiedName(&tag, nullptr))) return false;
        if (depth == 0) {
            if (wcscmp(tag, expectedRoot) != 0) return false;
            foundRoot = true;
        } else if (depth == 1 && wcscmp(tag, L"subvm_info") == 0) {
            if (reader->MoveToAttributeByName(L"vmname", nullptr) != S_OK) return false;
            const wchar_t* name = nullptr;
            if (FAILED(reader->GetValue(&name, nullptr)) || !name || !*name) return false;
            std::wstring vmname(name);
            std::wstring vmtype;
            HRESULT moved = reader->MoveToAttributeByName(L"vmtype", nullptr);
            if (FAILED(moved)) return false;
            if (moved == S_OK) {
                const wchar_t* value = nullptr;
                if (FAILED(reader->GetValue(&value, nullptr))) return false;
                if (value) vmtype = value;
            }
            subvms.emplace_back(std::move(vmname), std::move(vmtype));
            if (FAILED(reader->MoveToElement())) return false;
        }
    }
    return result == S_FALSE && foundRoot;
}

// Read vmpath of every active direct subvm_info child with vmtype="py" (case-insensitive).
// XML comments never count as active declarations.
inline bool readHostVMPyVmPaths(const std::wstring& path, const wchar_t* expectedRoot,
                                std::vector<std::wstring>& vmpaths)
{
    vmpaths.clear();
    CComPtr<IStream> stream;
    if (FAILED(SHCreateStreamOnFileEx(path.c_str(), STGM_READ | STGM_SHARE_DENY_WRITE,
                                    FILE_ATTRIBUTE_NORMAL, FALSE, nullptr, &stream))) return false;
    CComPtr<IXmlReader> reader;
    if (FAILED(CreateXmlReader(__uuidof(IXmlReader), reinterpret_cast<void**>(&reader), nullptr)) ||
        FAILED(reader->SetProperty(XmlReaderProperty_DtdProcessing, DtdProcessing_Prohibit)) ||
        FAILED(reader->SetInput(stream))) return false;
    bool foundRoot = false;
    XmlNodeType type;
    HRESULT result;
    while ((result = reader->Read(&type)) == S_OK) {
        if (type != XmlNodeType_Element) continue;
        UINT depth = 0;
        const wchar_t* tag = nullptr;
        if (FAILED(reader->GetDepth(&depth)) || FAILED(reader->GetQualifiedName(&tag, nullptr))) return false;
        if (depth == 0) {
            if (wcscmp(tag, expectedRoot) != 0) return false;
            foundRoot = true;
        } else if (depth == 1 && wcscmp(tag, L"subvm_info") == 0) {
            bool isPy = false;
            if (reader->MoveToAttributeByName(L"vmtype", nullptr) == S_OK) {
                const wchar_t* vmtype = nullptr;
                if (FAILED(reader->GetValue(&vmtype, nullptr))) return false;
                if (vmtype && _wcsicmp(vmtype, L"py") == 0) isPy = true;
            }
            if (isPy && reader->MoveToAttributeByName(L"vmpath", nullptr) == S_OK) {
                const wchar_t* vmpath = nullptr;
                if (FAILED(reader->GetValue(&vmpath, nullptr))) return false;
                if (vmpath && *vmpath) vmpaths.emplace_back(vmpath);
            }
            if (FAILED(reader->MoveToElement())) return false;
        }
    }
    return result == S_FALSE && foundRoot;
}

// An attribute of a direct child element (default hostvm_info) of a main config (keelhost.xml, or
// legacy hostvm.xml), such as projects_dir or logcollector_info/@log_path. Returns false when the
// file cannot be read or is not a main config; otherwise found tells whether the element has the
// attribute. Only a direct child counts, and a commented-out element does not.
inline bool readHostVMElementAttribute(const std::wstring& path, const wchar_t* elementName,
                                       const wchar_t* name, std::wstring& value, bool& found)
{
    value.clear();
    found = false;
    CComPtr<IStream> stream;
    if (FAILED(SHCreateStreamOnFileEx(path.c_str(), STGM_READ | STGM_SHARE_DENY_WRITE,
                                    FILE_ATTRIBUTE_NORMAL, FALSE, nullptr, &stream))) return false;
    CComPtr<IXmlReader> reader;
    if (FAILED(CreateXmlReader(__uuidof(IXmlReader), reinterpret_cast<void**>(&reader), nullptr)) ||
        FAILED(reader->SetProperty(XmlReaderProperty_DtdProcessing, DtdProcessing_Prohibit)) ||
        FAILED(reader->SetInput(stream))) return false;
    bool foundRoot = false;
    XmlNodeType type;
    HRESULT result;
    while ((result = reader->Read(&type)) == S_OK) {
        if (type != XmlNodeType_Element) continue;
        UINT depth = 0;
        const wchar_t* tag = nullptr;
        if (FAILED(reader->GetDepth(&depth)) || FAILED(reader->GetQualifiedName(&tag, nullptr))) return false;
        if (depth == 0) {
            if (wcscmp(tag, L"hostvm_server") != 0) return false;
            foundRoot = true;
        } else if (depth == 1 && wcscmp(tag, elementName) == 0 && !found) {
            HRESULT moved = reader->MoveToAttributeByName(name, nullptr);
            if (FAILED(moved)) return false;
            if (moved == S_OK) {
                const wchar_t* text = nullptr;
                if (FAILED(reader->GetValue(&text, nullptr))) return false;
                value = text ? text : L"";
                found = true;
                if (FAILED(reader->MoveToElement())) return false;
            }
        }
    }
    return result == S_FALSE && foundRoot;
}

inline bool readHostVMInfoAttribute(const std::wstring& path, const wchar_t* name, std::wstring& value,
                                    bool& found)
{
    return readHostVMElementAttribute(path, L"hostvm_info", name, value, found);
}
