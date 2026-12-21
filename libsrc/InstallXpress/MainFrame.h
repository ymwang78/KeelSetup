#pragma once

#include <atomic>
#include <functional>
#include <mutex>
#include <string>
#include <vector>
#include <Utility/DirUtility.h>
#include <Utility/ResourceHandler.h>
#include "AsyncInstallState.h"

#define WM_INSTALLPROGRES_MSG (WM_USER+2000)

class InstallLua;
struct InstallXpress_Init_t;

class CMainFrame final : public WindowImplBase
{
    unsigned _UnzipFileAsyncThread(void* param);
public:
	CMainFrame(InstallXpress_Init_t* init_t);
	~CMainFrame();
	static CMainFrame* GetInstance();

public:
	void InitWindow();
	LPCTSTR GetWindowClassName(void) const;
	UILIB_RESOURCETYPE GetResourceType() const;
	CDuiString GetSkinFile();
	CDuiString GetSkinFolder();
	LRESULT ResponseDefaultKeyEvent(WPARAM wParam);
	CControlUI* CreateControl(LPCTSTR pstrClass);
	void OnFinalMessage(HWND hWnd);
	void Notify(TNotifyUI& msg);

	LRESULT HandleMessage(UINT uMsg, WPARAM wParam, LPARAM lParam);
	LRESULT HandleCustomMessage(UINT uMsg, WPARAM wParam, LPARAM lParam, BOOL& bHandled);

public:
	void WindowInitialized();
	void _OnClickBtn(TNotifyUI &msg);
	void _OnSelChanged(TNotifyUI &msg);
	void InstallSetup();
	int  UnzipFileAsync(unsigned resourceId, const std::wstring& strUnzipDir, int nNotifyID);
	int  UnzipFileAsync(const std::wstring& strZipFile, const std::wstring& strUnzipDir, int nNotifyID);
	int  UnzipFileAsync(const std::vector<UINT>& resourceIDs, const std::wstring& strUnzipDir, const std::vector<std::wstring>& skipPrefixes = {});
	int  UnzipFileAsync(const std::vector<InstallXpress_UnzipJob>& jobs);
	void InstallZip(UINT nResourceID, const std::wstring& strUnzipDir, int nNotifyID);
	void InstallZip(const std::vector<UINT>& resourceIDs, const std::wstring& strUnzipDir, const std::vector<std::wstring>& skipPrefixes = {});
	void InstallZipParallel(const std::vector<ResourceHandler*>& resources, const std::vector<UINT>& resourceIDs, const std::wstring& strUnzipDir, const std::vector<std::wstring>& skipPrefixes);
	void InstallZipParallel(const std::vector<ResourceHandler*>& resources, const std::vector<InstallXpress_UnzipJob>& jobs);
	void SplitStringW(const WCHAR *pSrc, WCHAR chMark, std::vector<std::wstring> &vecStrings, BOOL bOnce);
	void OnInstallFailed(const char* stage);
	bool IsOnUiThread() const;
	void InvokeOnUiThread(const std::function<void()>& fn);
	bool RequestAsyncPrepare(const std::string& luaFuncName);
	void EnqueueUnzipProgress(int nNotifyID, unsigned int totalFileNum, unsigned int currentFileIndex,
	                          unsigned long long totalSize, unsigned long long currentSize);
	
public:
	static	unsigned int _stdcall InstallThread(void* param);
	ResourceHandler* LoadResourceFile(UINT uId, LPCTSTR strName);
	const CDirUtility& DirUtility() const { return m_dirUtility; }
	CPaintManagerUI& PaintManager() { return m_PaintManager; }

private:
	bool HasActiveWorker() const;
	void JoinAndCloseThread(HANDLE& hThread);
	void FlushPendingAsyncPrepare();
	void StartAsyncPrepareThread(const std::string& luaFuncName);
	void StartAsyncPostSetup();
	void StartAsyncAbortCleanup(const char* stage, bool markFailed);
	void DrainCoalescedProgress();
	void DrainCompletedWorkers();
	void UpdateWorkerPollTimer();
	void MaybeCompletePendingClose();
	void InitLocalizedStrings();
	int  SubmitUnzipRequest(const installxpress::UnzipRequest& request);
	bool LaunchUnzipThread(const installxpress::UnzipRequest& request);
	void PublishUnzipDone(bool ok, int notifyId);

    InstallXpress_Init_t* m_pInit;
	bool m_bcloseInstall;
	bool m_bWindowInitialized;
	std::wstring m_strAppExePath;
	std::wstring m_strInstallFailedText;

	CDirUtility  m_dirUtility;
	std::mutex m_resMutex;
	std::map<UINT, ResourceHandler*> m_resHandlerMap;
	InstallLua* m_luaPtr;

	CButtonUI*	  m_pCloseBtn;
	CLabelUI*     m_pTipLabel;
	CProgressUI*  m_pProgress;

	DWORD m_uiThreadId;
	std::atomic<bool> m_bLuaBusyOnWorker;
	std::atomic<bool> m_bUnzipRunning;
	std::atomic<bool> m_bWindowDestroyed;
	bool m_bClosePending;
	bool m_bWorkerPollTimerActive;
	std::string m_pendingPrepareFunc;
	// The thread running the PrepareInstall Lua function (0 when none): FilePathUnzip calls from it
	// wait in m_pendingUnzip until it returns.
	std::atomic<DWORD> m_prepareThreadId;
	installxpress::UnzipRequestQueue m_pendingUnzip;

	installxpress::CoalescedProgressQueue m_progressQueue;
	installxpress::AsyncStageState m_asyncState;

	HANDLE m_hPrepareThread;
	HANDLE m_hUnzipThread;
	HANDLE m_hPostSetupThread;
	HANDLE m_hAbortThread;
};
