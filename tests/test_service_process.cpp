// installx.ServiceState (libsrc/InstallXpress/ServiceState.h) and installx.ProcessStopAtPath
// (libsrc/InstallXpress/ProcessPath.h): what a setup that pauses services and stops processes relies
// on. The ProcessStopAtPath cases start copies of this test program from scratch directories under
// %TEMP%, deleted afterwards.
#include <gtest/gtest.h>
#include <windows.h>
#include <filesystem>
#include <string>
#include <vector>
#include "../libsrc/InstallXpress/ProcessPath.h"
#include "../libsrc/InstallXpress/ServiceState.h"

namespace {

// A copy of this program started with this argument only waits, standing in for an installed
// executable such as DataCollector.exe.
const wchar_t kChildArg[] = L"--keelsetup-test-child";

TEST(ServiceState, OnlyServiceDoesNotExistIsAbsent)
{
    EXPECT_EQ(serviceStateFromOpenError(ERROR_SERVICE_DOES_NOT_EXIST).kind, ServiceStateResult::Absent);
    for (DWORD error : {DWORD(ERROR_ACCESS_DENIED), DWORD(ERROR_INVALID_NAME), DWORD(ERROR_INVALID_HANDLE),
                        DWORD(RPC_S_SERVER_UNAVAILABLE), DWORD(ERROR_SERVICE_REQUEST_TIMEOUT)}) {
        ServiceStateResult result = serviceStateFromOpenError(error);
        EXPECT_EQ(result.kind, ServiceStateResult::Unknown) << error;
        EXPECT_EQ(result.error, error);
        EXPECT_EQ(result.state, nullptr);
    }
}

TEST(ServiceState, FailedQueryIsUnknownWithItsError)
{
    ServiceStateResult result = serviceStateFromError(ERROR_ACCESS_DENIED);
    EXPECT_EQ(result.kind, ServiceStateResult::Unknown);
    EXPECT_EQ(result.error, (DWORD)ERROR_ACCESS_DENIED);
    // A failure that did not set an error still reads as a failure, never as success.
    result = serviceStateFromError(ERROR_SUCCESS);
    EXPECT_EQ(result.kind, ServiceStateResult::Unknown);
    EXPECT_NE(result.error, (DWORD)ERROR_SUCCESS);
}

TEST(ServiceState, StatusNames)
{
    const struct { DWORD state; const char* name; } cases[] = {
        {SERVICE_RUNNING, "running"}, {SERVICE_STOPPED, "stopped"}, {SERVICE_START_PENDING, "start_pending"},
        {SERVICE_STOP_PENDING, "stop_pending"}, {SERVICE_CONTINUE_PENDING, "continue_pending"},
        {SERVICE_PAUSE_PENDING, "pause_pending"}, {SERVICE_PAUSED, "paused"},
    };
    for (const auto& c : cases) {
        ServiceStateResult result = serviceStateFromStatus(c.state);
        EXPECT_EQ(result.kind, ServiceStateResult::Known);
        ASSERT_NE(result.state, nullptr);
        EXPECT_STREQ(result.state, c.name);
    }
    // A state Windows does not define is not taken for any of them.
    ServiceStateResult odd = serviceStateFromStatus(0);
    EXPECT_EQ(odd.kind, ServiceStateResult::Unknown);
    EXPECT_EQ(odd.error, (DWORD)ERROR_INVALID_DATA);
    EXPECT_EQ(serviceStateFromStatus(99).kind, ServiceStateResult::Unknown);
}

TEST(ServiceState, LiveQueries)
{
    // The RPC endpoint mapper always runs.
    ServiceStateResult rpc = queryServiceState(L"RpcSs");
    ASSERT_EQ(rpc.kind, ServiceStateResult::Known);
    EXPECT_STREQ(rpc.state, "running");

    std::wstring missing = L"KeelSetupTestNoSuchService" + std::to_wstring(GetCurrentProcessId());
    EXPECT_EQ(queryServiceState(missing).kind, ServiceStateResult::Absent);

    // A name no service can have makes OpenService fail with another error than "does not exist":
    // the state is unknown, not "absent" and not "stopped".
    ServiceStateResult invalid = queryServiceState(L"Keel\\Setup/Test");
    EXPECT_EQ(invalid.kind, ServiceStateResult::Unknown);
    EXPECT_NE(invalid.error, (DWORD)ERROR_SUCCESS);
    EXPECT_NE(invalid.error, (DWORD)ERROR_SERVICE_DOES_NOT_EXIST);
}

class ProcessStopAtPathFixture : public ::testing::Test {
protected:
    std::filesystem::path root;
    std::vector<PROCESS_INFORMATION> started;

    void SetUp() override
    {
        wchar_t temp[MAX_PATH];
        ASSERT_NE(GetTempPathW(MAX_PATH, temp), 0u);
        root = std::filesystem::path(temp) / (L"KeelSetupTest-ProcessPath-" + std::to_wstring(GetCurrentProcessId()));
        std::filesystem::remove_all(root);
        std::filesystem::create_directories(root);
    }

    void TearDown() override
    {
        for (PROCESS_INFORMATION& pi : started) {
            if (WaitForSingleObject(pi.hProcess, 0) == WAIT_TIMEOUT) {
                TerminateProcess(pi.hProcess, 0);
                WaitForSingleObject(pi.hProcess, 10000);
            }
            CloseHandle(pi.hThread);
            CloseHandle(pi.hProcess);
        }
        std::error_code ignored;
        std::filesystem::remove_all(root, ignored);
    }

    // Copies this program to <root>\<dir>\DataCollector.exe.
    std::filesystem::path install(const std::wstring& dir)
    {
        wchar_t self[MAX_PATH];
        EXPECT_NE(GetModuleFileNameW(nullptr, self, MAX_PATH), 0u);
        std::filesystem::path target = root / dir / L"DataCollector.exe";
        std::filesystem::create_directories(target.parent_path());
        std::filesystem::copy_file(self, target, std::filesystem::copy_options::overwrite_existing);
        return target;
    }

    HANDLE run(const std::filesystem::path& exe)
    {
        std::wstring command = L"\"" + exe.wstring() + L"\" " + kChildArg;
        STARTUPINFOW si = { sizeof(si) };
        PROCESS_INFORMATION pi = {};
        if (!CreateProcessW(exe.c_str(), &command[0], nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr,
                            nullptr, &si, &pi)) {
            ADD_FAILURE() << "CreateProcess " << GetLastError();
            return nullptr;
        }
        started.push_back(pi);
        return pi.hProcess;
    }
};

// Round 3 P1 #2: several DataCollector.exe run at once, two from this installation and one from
// another. Stopping this installation's executable by its path ends both of its instances and
// leaves the other installation's running, as a stop by the bare image name would not.
TEST_F(ProcessStopAtPathFixture, StopsOnlyTheInstancesOfThatPath)
{
    std::filesystem::path ours = install(L"TaijiControl\\TaiJiDataClient");
    std::filesystem::path other = install(L"Other\\TaiJiDataClient");
    HANDLE ours1 = run(ours);
    HANDLE ours2 = run(ours);
    HANDLE foreign = run(other);
    ASSERT_NE(ours1, nullptr);
    ASSERT_NE(ours2, nullptr);
    ASSERT_NE(foreign, nullptr);
    ASSERT_EQ(WaitForSingleObject(ours1, 200), (DWORD)WAIT_TIMEOUT);
    ASSERT_EQ(WaitForSingleObject(ours2, 0), (DWORD)WAIT_TIMEOUT);
    ASSERT_EQ(WaitForSingleObject(foreign, 0), (DWORD)WAIT_TIMEOUT);

    EXPECT_EQ(stopProcessAtPath(ours.wstring()), (DWORD)ERROR_SUCCESS);
    EXPECT_EQ(WaitForSingleObject(ours1, 10000), (DWORD)WAIT_OBJECT_0);
    EXPECT_EQ(WaitForSingleObject(ours2, 10000), (DWORD)WAIT_OBJECT_0);
    EXPECT_EQ(WaitForSingleObject(foreign, 500), (DWORD)WAIT_TIMEOUT) << "another installation's instance was stopped";

    // Nothing of ours runs any more; a second call is a no-op that still leaves the other alone.
    EXPECT_EQ(stopProcessAtPath(ours.wstring()), (DWORD)ERROR_SUCCESS);
    EXPECT_EQ(WaitForSingleObject(foreign, 0), (DWORD)WAIT_TIMEOUT);
}

// An executable that is not there runs nowhere: success, and nothing else is touched.
TEST_F(ProcessStopAtPathFixture, MissingExecutableStopsNothing)
{
    std::filesystem::path other = install(L"Other\\TaiJiDataClient");
    HANDLE foreign = run(other);
    ASSERT_NE(foreign, nullptr);
    EXPECT_EQ(stopProcessAtPath((root / L"TaijiControl\\TaiJiDataClient\\DataCollector.exe").wstring()),
              (DWORD)ERROR_SUCCESS);
    EXPECT_EQ(WaitForSingleObject(foreign, 500), (DWORD)WAIT_TIMEOUT);
}

}  // namespace

int wmain(int argc, wchar_t** argv)
{
    if (argc == 2 && wcscmp(argv[1], kChildArg) == 0) {
        Sleep(120000);
        return 0;
    }
    ::testing::InitGoogleTest(&argc, argv);
    return RUN_ALL_TESTS();
}
