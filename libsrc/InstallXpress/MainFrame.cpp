#include "stdafx.h"
#include <atomic>  // used by InstallZipParallel
#include "MainFrame.h"
#include "Utility\DirUtility.h"
#include "Utility\RegOperation.h"
#include "Utility\TypeConvertUtil.h"
#include "Utility\IniOperation.h"
#include "UnZip7z.h"
#include "Utility/log.h"
#include "LuaExtention.h"
#include "InstallXpress.h"

#include <ShlObj.h>
#include <process.h>
#include <shellapi.h>
#include <TlHelp32.h>

#define  LEFTOFFSET 26            //进度条左侧距离;
#define  BUTTONMINSIZE 200		  //按钮最小值;
#define  PORGRESSSHOWSEPLEN 50	  //进度条显示定时器步长;
#define  PORGRESSHIDESEPLEN 20	  //进度条隐藏定时器步长;

#define  WMPROGRESS_TIMER WM_USER+1000
#define  WMPROGRESSFINISH_TIMER WM_USER+1001
#define  WMEXPROCESS_TIMER WM_USER+1002
#define  WMBKCHANGE_TIMER	WM_USER+1003
#define  WMWORKER_POLL_TIMER (WM_USER+1004)

#define  MOVESIZE 20
#define  WM_INSTALLSITEPROGRES_MSG WM_USER+2001
#define  WM_UI_INVOKE_MSG WM_USER+2002
#define  WM_PREPARE_DONE_MSG WM_USER+2003
#define  WM_POSTSETUP_DONE_MSG WM_USER+2004
#define  WM_ABORT_DONE_MSG WM_USER+2005

static CMainFrame* _sglMainFrame = 0;

CMainFrame::CMainFrame(InstallXpress_Init_t* init_t)
    : m_pInit(init_t)
    , m_bcloseInstall(false)
    , m_bWindowInitialized(false)
    , m_strInstallFailedText(L"\x5B89\x88C5\x5931\x8D25")
    , m_pCloseBtn(NULL)
    , m_pTipLabel(NULL)
    , m_pProgress(NULL)
    , m_uiThreadId(::GetCurrentThreadId())
    , m_bLuaBusyOnWorker(false)
    , m_bUnzipRunning(false)
    , m_bWindowDestroyed(false)
    , m_bClosePending(false)
    , m_bWorkerPollTimerActive(false)
    , m_prepareThreadId(0)
    , m_hPrepareThread(NULL)
    , m_hUnzipThread(NULL)
    , m_hPostSetupThread(NULL)
    , m_hAbortThread(NULL)
    , m_dirUtility()
    , m_luaPtr(0)
{
    _sglMainFrame = this;
}

CMainFrame::~CMainFrame()
{
	PostQuitMessage(0);
}

CMainFrame* CMainFrame::GetInstance()
{
	return _sglMainFrame;
}

void CMainFrame::InitWindow()
{
	CenterWindow();
}

LPCTSTR CMainFrame::GetWindowClassName(void) const
{
	return _T("InstallXpressMainFrame");
}

UILIB_RESOURCETYPE CMainFrame::GetResourceType() const
{
	return UILIB_RESOURCE;
}

CDuiString CMainFrame::GetSkinFile()
{
    return CDuiString(m_pInit->szSkinXML);
}

CDuiString CMainFrame::GetSkinFolder()
{
	return _T("");
}

LRESULT CMainFrame::ResponseDefaultKeyEvent(WPARAM wParam)
{
	return 0;
}

CControlUI* CMainFrame::CreateControl(LPCTSTR pstrClass)
{
	return WindowImplBase::CreateControl(pstrClass);
}

void CMainFrame::OnFinalMessage(HWND hWnd)
{
	m_bWindowDestroyed.store(true);
	__super::OnFinalMessage(hWnd);
	JoinAndCloseThread(m_hPrepareThread);
	JoinAndCloseThread(m_hUnzipThread);
	JoinAndCloseThread(m_hPostSetupThread);
	JoinAndCloseThread(m_hAbortThread);
	if (_sglMainFrame == this) {
		_sglMainFrame = nullptr;
	}
	delete this;
}

void CMainFrame::Notify(TNotifyUI& msg)
{
	if (_tcsicmp(msg.sType, DUI_MSGTYPE_WINDOWINIT) == 0) {
		WindowInitialized();
        return;
	}
	else if (_tcsicmp(msg.sType, DUI_MSGTYPE_CLICK) == 0) {
		_OnClickBtn(msg);
    }
	else if (_tcsicmp(msg.sType, DUI_MSGTYPE_SELECTCHANGED) == 0) {
		_OnSelChanged(msg);
	}
    WindowImplBase::Notify(msg);
}

LRESULT CMainFrame::HandleMessage(UINT uMsg, WPARAM wParam, LPARAM lParam)
{
	if (uMsg == WM_SYSCOMMAND && (wParam & 0xFFF0) == SC_CLOSE)
	{
		if (HasActiveWorker()) {
			m_bClosePending = true;
			UpdateWorkerPollTimer();
			return 0;
		}
	}
	else if (uMsg == WM_CLOSE)
	{
		if (HasActiveWorker()) {
			m_bClosePending = true;
			UpdateWorkerPollTimer();
			return 0;
		}
	}
	else if (uMsg == WM_DESTROY)
	{
		m_bWindowDestroyed.store(true);
		if (m_bWorkerPollTimerActive) {
			::KillTimer(this->GetHWND(), WMWORKER_POLL_TIMER);
			m_bWorkerPollTimerActive = false;
		}
	}
	else if (uMsg == WM_TIMER)
	{
		if (wParam == WMWORKER_POLL_TIMER)
		{
			DrainCoalescedProgress();
			DrainCompletedWorkers();
			MaybeCompletePendingClose();
			UpdateWorkerPollTimer();
			return 0;
		}
		else if (wParam == WMPROGRESS_TIMER)
		{
			if (NULL == m_pProgress)
			{
				::KillTimer(this->GetHWND(), WMPROGRESS_TIMER);
			}
			else
			{
				RECT rc = m_pProgress->GetPos();
				if (rc.left - MOVESIZE < LEFTOFFSET)
				{
					::KillTimer(this->GetHWND(), WMPROGRESS_TIMER);
					return 0;
				}
				rc.left -= MOVESIZE;
				rc.right += MOVESIZE;
				m_pProgress->SetPos(rc);
			}
		}
		else if (WMEXPROCESS_TIMER == wParam)
		{
		}
		else if (WMPROGRESSFINISH_TIMER == wParam)
		{
			if (NULL == m_pProgress)
			{
				::KillTimer(this->GetHWND(), WMPROGRESSFINISH_TIMER);
				return 0;
			}

			RECT rc = m_pProgress->GetPos();
			if (rc.right - rc.left <= BUTTONMINSIZE)
			{
				::KillTimer(this->GetHWND(), WMPROGRESSFINISH_TIMER);

				CHorizontalLayoutUI *pHlayout = static_cast<CHorizontalLayoutUI*>(m_PaintManager.FindControl(_T("finishlayout")));
				if (pHlayout) pHlayout->SetVisible(true);

				CButtonUI* pstarusebtn = static_cast<CButtonUI*>(m_PaintManager.FindControl(_T("starusebtn")));
				if (pstarusebtn) pstarusebtn->SetVisible(true);
				if (m_pProgress) m_pProgress->SetVisible(false);
				if (m_pCloseBtn) m_pCloseBtn->SetEnabled(true);
				return 0;
			}
			rc.left += MOVESIZE;
			rc.right -= MOVESIZE;
			m_pProgress->SetPos(rc);
		}
	}
	return WindowImplBase::HandleMessage(uMsg, wParam, lParam);
}

// Setup cannot complete: stay on the progress page with the close button enabled, and record the
// failure so InstallXpress_WinMain returns a non-zero exit code. A silent install has nobody to
// click close, so it requests close (deferred safely if any worker is still unwinding).
void CMainFrame::OnInstallFailed(const char* stage)
{
    APPLOG(Log::LOG_ERROR)("Installation failed %s\n", stage);
    m_pInit->bInstallFailed = true;
    InvokeOnUiThread([this]() {
        if (m_pProgress) m_pProgress->SetText(m_strInstallFailedText.c_str());
        if (m_pCloseBtn) m_pCloseBtn->SetEnabled(true);
        if (m_pInit->bSilentInstall) {
            m_bClosePending = true;
            UpdateWorkerPollTimer();
            MaybeCompletePendingClose();
        }
    });
}

bool CMainFrame::IsOnUiThread() const
{
    return ::GetCurrentThreadId() == m_uiThreadId;
}

void CMainFrame::InvokeOnUiThread(const std::function<void()>& fn)
{
    if (!fn || m_bWindowDestroyed.load()) return;
    HWND hWnd = this->GetHWND();
    if (!::IsWindow(hWnd)) return;
    if (IsOnUiThread()) {
        fn();
        return;
    }
    ::SendMessage(hWnd, WM_UI_INVOKE_MSG, 0, reinterpret_cast<LPARAM>(&fn));
}

bool CMainFrame::HasActiveWorker() const
{
    return m_bLuaBusyOnWorker.load()
        || m_bUnzipRunning.load()
        || m_hPrepareThread != NULL
        || m_hUnzipThread != NULL
        || m_hPostSetupThread != NULL
        || m_hAbortThread != NULL;
}

void CMainFrame::JoinAndCloseThread(HANDLE& hThread)
{
    if (hThread != NULL) {
        WaitForSingleObject(hThread, INFINITE);
        CloseHandle(hThread);
        hThread = NULL;
    }
}

void CMainFrame::UpdateWorkerPollTimer()
{
    if (m_bWindowDestroyed.load()) return;
    HWND hWnd = this->GetHWND();
    if (!::IsWindow(hWnd)) return;
    if (HasActiveWorker() || m_bClosePending) {
        if (!m_bWorkerPollTimerActive) {
            if (::SetTimer(hWnd, WMWORKER_POLL_TIMER, 100, NULL) != 0) {
                m_bWorkerPollTimerActive = true;
            }
        }
    } else if (m_bWorkerPollTimerActive) {
        ::KillTimer(hWnd, WMWORKER_POLL_TIMER);
        m_bWorkerPollTimerActive = false;
    }
}

void CMainFrame::MaybeCompletePendingClose()
{
    if (m_bClosePending && !HasActiveWorker() && !m_bWindowDestroyed.load() && ::IsWindow(this->GetHWND())) {
        if (!::PostMessage(this->GetHWND(), WM_CLOSE, 0, 0)) {
            UpdateWorkerPollTimer();
        }
    }
}

void CMainFrame::EnqueueUnzipProgress(int nNotifyID, unsigned int totalFileNum,
                                      unsigned int currentFileIndex,
                                      unsigned long long totalSize,
                                      unsigned long long currentSize)
{
    HWND hWnd = this->GetHWND();
    m_progressQueue.Enqueue(nNotifyID, totalFileNum, currentFileIndex, totalSize, currentSize,
        [hWnd]() {
            return ::PostMessage(hWnd, WM_INSTALLPROGRES_MSG, 0, (LPARAM)-3) != FALSE;
        });
}

void CMainFrame::DrainCoalescedProgress()
{
    if (m_bWindowDestroyed.load() || m_bLuaBusyOnWorker.load() || m_luaPtr == nullptr) {
        return;
    }
    // One entry per archive that reported since the last drain, in ascending notifyId order: each
    // archive's latest file index and size with its own bytes, reported to Lua one ID at a time.
    std::vector<installxpress::CoalescedProgressSnapshot> pending;
    if (m_progressQueue.Drain(pending)) {
        for (const installxpress::CoalescedProgressSnapshot& snap : pending) {
            if (m_bWindowDestroyed.load() || m_luaPtr == nullptr) {
                break;
            }
            m_luaPtr->OnUnzipProgress(snap.notifyId, (int)snap.totalFileNum, (int)snap.currentFileIndex,
                                      (long long)snap.totalSize, (long long)snap.accumulatedBytes);
        }
    }
}

void CMainFrame::InitLocalizedStrings()
{
    if (m_luaPtr != nullptr) {
        std::string fromLua = m_luaPtr->QueryByKey_String("InstallFailedText");
        if (!fromLua.empty()) {
            m_strInstallFailedText = Utf82Unicode(fromLua.c_str());
            return;
        }
    }
    CControlUI* pLicense = m_PaintManager.FindControl(_T("lookprotbtn"));
    CControlUI* pProg = m_PaintManager.FindControl(_T("installprogress"));
    bool isEnglish = (pLicense && pLicense->GetText() == _T("License Agreement"))
                  || (pProg && pProg->GetText() == _T("Loading"));
    m_strInstallFailedText = isEnglish ? L"Installation Failed" : L"\x5B89\x88C5\x5931\x8D25";
}

bool CMainFrame::RequestAsyncPrepare(const std::string& luaFuncName)
{
    if (m_luaPtr == nullptr || luaFuncName.empty() || !IsOnUiThread()) {
        return false;
    }
    if (m_bLuaBusyOnWorker.load() || !m_pendingPrepareFunc.empty()) {
        return false;
    }
    m_pendingPrepareFunc = luaFuncName;
    return true;
}

void CMainFrame::FlushPendingAsyncPrepare()
{
    if (m_pendingPrepareFunc.empty()) {
        return;
    }
    std::string funcName = std::move(m_pendingPrepareFunc);
    m_pendingPrepareFunc.clear();
    StartAsyncPrepareThread(funcName);
}

void CMainFrame::StartAsyncPrepareThread(const std::string& luaFuncName)
{
    if (m_luaPtr == nullptr || m_bLuaBusyOnWorker.exchange(true)) {
        OnInstallFailed("starting PrepareInstall");
        return;
    }
    m_asyncState.Reset();
    m_pendingUnzip.Clear();
    struct PrepareCtx {
        CMainFrame* frame;
        std::string funcName;
        HWND hWnd;
    };
    auto* ctx = new PrepareCtx{ this, luaFuncName, this->GetHWND() };
    HANDLE h = (HANDLE)_beginthreadex(NULL, 0, [](void* p) -> unsigned {
        auto* c = static_cast<PrepareCtx*>(p);
        HRESULT hr = ::CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
        // Set before the Lua function runs and cleared before completion is published, so every
        // FilePathUnzip it makes is queued for the UI thread (SubmitUnzipRequest).
        c->frame->m_prepareThreadId.store(::GetCurrentThreadId());
        bool ok = c->frame->m_luaPtr->CallStrictStatusFunction(c->funcName);
        c->frame->m_prepareThreadId.store(0);
        if (SUCCEEDED(hr)) {
            ::CoUninitialize();
        }
        HWND hWnd = c->hWnd;
        c->frame->m_asyncState.PublishPrepareDone(ok, [hWnd]() {
            return ::PostMessage(hWnd, WM_PREPARE_DONE_MSG, 0, 0) != FALSE;
        });
        delete c;
        return 0u;
    }, ctx, 0, NULL);
    if (h == NULL) {
        delete ctx;
        m_bLuaBusyOnWorker.store(false);
        OnInstallFailed("creating PrepareInstall thread");
        return;
    }
    m_hPrepareThread = h;
    UpdateWorkerPollTimer();
}

void CMainFrame::StartAsyncPostSetup()
{
    if (m_luaPtr == nullptr) {
        m_asyncState.PublishPostSetupDone(false, nullptr);
        DrainCompletedWorkers();
        return;
    }
    m_bLuaBusyOnWorker.store(true);
    struct PostCtx {
        CMainFrame* frame;
        HWND hWnd;
    };
    auto* ctx = new PostCtx{ this, this->GetHWND() };
    HANDLE h = (HANDLE)_beginthreadex(NULL, 0, [](void* p) -> unsigned {
        auto* c = static_cast<PostCtx*>(p);
        HRESULT hr = ::CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
        bool ok = c->frame->m_luaPtr->PostSetup();
        if (SUCCEEDED(hr)) {
            ::CoUninitialize();
        }
        HWND hWnd = c->hWnd;
        c->frame->m_asyncState.PublishPostSetupDone(ok, [hWnd]() {
            return ::PostMessage(hWnd, WM_POSTSETUP_DONE_MSG, 0, 0) != FALSE;
        });
        delete c;
        return 0u;
    }, ctx, 0, NULL);
    if (h == NULL) {
        delete ctx;
        m_bLuaBusyOnWorker.store(false);
        bool ok = m_luaPtr->PostSetup();
        m_asyncState.PublishPostSetupDone(ok, nullptr);
        DrainCompletedWorkers();
        return;
    }
    m_hPostSetupThread = h;
    UpdateWorkerPollTimer();
}

void CMainFrame::StartAsyncAbortCleanup(const char* stage, bool markFailed)
{
    installxpress::AbortResult res{ stage ? stage : "aborted", markFailed };
    if (m_luaPtr == nullptr) {
        if (res.markFailed) OnInstallFailed(res.stage.c_str());
        MaybeCompletePendingClose();
        UpdateWorkerPollTimer();
        return;
    }
    m_bLuaBusyOnWorker.store(true);
    struct AbortCtx {
        CMainFrame* frame;
        HWND hWnd;
        installxpress::AbortResult result;
    };
    auto* ctx = new AbortCtx{ this, this->GetHWND(), res };
    HANDLE h = (HANDLE)_beginthreadex(NULL, 0, [](void* p) -> unsigned {
        auto* c = static_cast<AbortCtx*>(p);
        HRESULT hr = ::CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
        c->frame->m_luaPtr->CallVoidIfExists("OnInstallAborted");
        if (SUCCEEDED(hr)) {
            ::CoUninitialize();
        }
        HWND hWnd = c->hWnd;
        c->frame->m_asyncState.PublishAbortDone(c->result, [hWnd]() {
            return ::PostMessage(hWnd, WM_ABORT_DONE_MSG, 0, 0) != FALSE;
        });
        delete c;
        return 0u;
    }, ctx, 0, NULL);
    if (h == NULL) {
        delete ctx;
        m_bLuaBusyOnWorker.store(false);
        m_luaPtr->CallVoidIfExists("OnInstallAborted");
        if (res.markFailed) OnInstallFailed(res.stage.c_str());
        MaybeCompletePendingClose();
        UpdateWorkerPollTimer();
        return;
    }
    m_hAbortThread = h;
    UpdateWorkerPollTimer();
}

void CMainFrame::DrainCompletedWorkers()
{
    bool progress = true;
    while (progress) {
        progress = false;

        bool prepOk = false;
        if (m_asyncState.ConsumePrepareDone(prepOk)) {
            progress = true;
            JoinAndCloseThread(m_hPrepareThread);
            m_bLuaBusyOnWorker.store(false);
            // Whatever FilePathUnzip form PrepareInstall used, its request waited here and starts
            // now, on the UI thread, with the Lua state free again.
            installxpress::UnzipRequest pending;
            bool hasPending = m_pendingUnzip.Take(pending);
            auto decision = installxpress::DecideAfterPrepare(prepOk, hasPending, m_bClosePending);
            if (decision.action == installxpress::PrepareNextAction::StartUnzip) {
                bool started = installxpress::StartUnzipRequest(pending, m_bUnzipRunning,
                    [this](const installxpress::UnzipRequest& request) { return LaunchUnzipThread(request); });
                if (!started) {
                    StartAsyncAbortCleanup("starting extraction", true);
                }
            } else {
                if (prepOk && !m_bClosePending && !hasPending) {
                    APPLOG(Log::LOG_ERROR)("PrepareInstall returned true without queuing unzip jobs\n");
                }
                StartAsyncAbortCleanup(decision.abortStage.c_str(), decision.markFailed);
            }
        }

        bool unzipOk = false;
        int unzipNotifyId = 0;
        if (m_asyncState.ConsumeUnzipDone(unzipOk, unzipNotifyId)) {
            progress = true;
            JoinAndCloseThread(m_hUnzipThread);
            m_bUnzipRunning.store(false);
            DrainCoalescedProgress();
            if (unzipOk && m_luaPtr != nullptr && !m_bWindowDestroyed.load()) {
                m_luaPtr->OnUnzipProgress(unzipNotifyId, -1, -1, -1, -1);
            }
            auto decision = installxpress::DecideAfterUnzip(unzipOk, m_bClosePending);
            if (decision.action == installxpress::UnzipNextAction::StartPostSetup) {
                StartAsyncPostSetup();
            } else {
                StartAsyncAbortCleanup(decision.abortStage.c_str(), decision.markFailed);
            }
        }

        bool postOk = false;
        if (m_asyncState.ConsumePostSetupDone(postOk)) {
            progress = true;
            JoinAndCloseThread(m_hPostSetupThread);
            m_bLuaBusyOnWorker.store(false);
            if (!postOk) {
                OnInstallFailed("in PostSetup");
                MaybeCompletePendingClose();
            } else if (m_pInit->bSilentInstall || m_bClosePending) {
                APPLOG(Log::LOG_TRACE)("Install completed; closing installer\n");
                m_bClosePending = true;
                MaybeCompletePendingClose();
            } else {
                // Start finish animation regardless of whether extraction was sequential or parallel
                SetTimer(this->GetHWND(), WMPROGRESSFINISH_TIMER, PORGRESSHIDESEPLEN, 0);
            }
        }

        installxpress::AbortResult abortRes;
        if (m_asyncState.ConsumeAbortDone(abortRes)) {
            progress = true;
            JoinAndCloseThread(m_hAbortThread);
            m_bLuaBusyOnWorker.store(false);
            if (abortRes.markFailed) {
                OnInstallFailed(abortRes.stage.c_str());
            }
            MaybeCompletePendingClose();
        }
    }
    UpdateWorkerPollTimer();
}

LRESULT CMainFrame::HandleCustomMessage(UINT uMsg, WPARAM wParam, LPARAM lParam, BOOL& bHandled)
{
	if (WM_UI_INVOKE_MSG == uMsg) {
        if (!m_bWindowDestroyed.load()) {
            auto* fn = reinterpret_cast<const std::function<void()>*>(lParam);
            if (fn && *fn) {
                (*fn)();
            }
        }
        bHandled = TRUE;
        return 0L;
    }
    if (WM_PREPARE_DONE_MSG == uMsg || WM_POSTSETUP_DONE_MSG == uMsg || WM_ABORT_DONE_MSG == uMsg) {
        DrainCompletedWorkers();
        bHandled = TRUE;
        return 0L;
    }
	if (WM_INSTALLPROGRES_MSG == uMsg) {
        if (lParam == (LPARAM)-3) {
            DrainCoalescedProgress();
            bHandled = TRUE;
        }
        else if (lParam == (LPARAM)-2 || lParam == (LPARAM)-1) {
            DrainCompletedWorkers();
            bHandled = TRUE;
        }
        else {
            notify_msg_t* pNotifyMsg = (notify_msg_t*)lParam;
            if (pNotifyMsg) {
                if (!m_bWindowDestroyed.load() && !m_bLuaBusyOnWorker.load() && m_luaPtr != nullptr) {
                    m_luaPtr->OnUnzipProgress(pNotifyMsg->nNotifyID, pNotifyMsg->totalFileNum, pNotifyMsg->currentFileIndex, pNotifyMsg->totalSize, pNotifyMsg->currentSize);
                }
                delete pNotifyMsg;
            }
            bHandled = TRUE;
        }
		return 0L;
	}
	return WindowImplBase::HandleCustomMessage(uMsg, wParam, lParam, bHandled);
}

std::string remove_bom(const char* str, size_t len) {
    if (str == NULL) return std::string();
    const unsigned char* ustr = (const unsigned char*)str;
    if (len >= 3 && ustr[0] == 0xEF && ustr[1] == 0xBB && ustr[2] == 0xBF) {
        return std::string(str + 3, len - 3);
    }
    return std::string(str, len);
}

void CMainFrame::WindowInitialized()
{
    if (m_bWindowInitialized)
        return;
    m_bWindowInitialized = true;
    m_uiThreadId = ::GetCurrentThreadId();

	SetIcon(m_pInit->nResourceIDIcon);

    m_luaPtr = new InstallLua(&m_PaintManager, UnicodeToUtf8(DirUtility().Version()));
    ResourceHandler* luaScript = LoadResourceFile(m_pInit->nResourceIDLua, _T("LUA_SCRIPT"));
    const char* script = (const char*) luaScript->GetData();
    if (script) {
        std::string luaText = remove_bom(script, luaScript->GetSize());
        m_luaPtr->load_string(luaText.data(), luaText.size());
    }
    else {
        APPLOG(Log::LOG_ERROR)("Load lua script failed");
    }
    m_luaPtr->OnInitialize();
    InitLocalizedStrings();

	m_pTipLabel = static_cast<CLabelUI*>(m_PaintManager.FindControl(_T("errortiplab")));
	m_pCloseBtn = static_cast<CButtonUI*>(m_PaintManager.FindControl(_T("closebtn")));
	m_pProgress = static_cast<CProgressUI*>(m_PaintManager.FindControl(_T("installprogress")));

    if (m_pInit->bSilentInstall) {
        APPLOG(Log::LOG_TRACE)("Silent install requested by /s\n");
        m_luaPtr->OnButtonClick("starinstallbtn");
        InstallSetup();
        FlushPendingAsyncPrepare();
    }
}

void CMainFrame::_OnClickBtn(TNotifyUI &msg)
{
    if (HasActiveWorker())
        return;
    m_luaPtr->OnButtonClick(UnicodeToUtf8((LPCTSTR)msg.pSender->GetName()));

	if (_tcsicmp(msg.pSender->GetName(), _T("starinstallbtn")) == 0) {
		InstallSetup();
	}
	else if (_tcsicmp(msg.pSender->GetName(), _T("starusebtn")) == 0) {
        PostMessage(WM_CLOSE, 0, 0);
	}
    FlushPendingAsyncPrepare();
}

void CMainFrame::_OnSelChanged(TNotifyUI &msg)
{
    if (HasActiveWorker())
        return;
    COptionUI* pCheck = static_cast<COptionUI*>(msg.pSender);
    if (pCheck) {
        m_luaPtr->OnSelChanged(UnicodeToUtf8((LPCTSTR)msg.pSender->GetName()),
            pCheck->IsSelected());
    }
}

// A FilePathUnzip(resourceID, dir[, notifyID]) extraction, run by InstallThread.
struct InstallXpress_Unzip_Context_t
{
    UINT nResourceID = 0;
    std::wstring strUnzipDir;
    int nNotifyID = 0;
};

unsigned int _stdcall CMainFrame::InstallThread(void* param)
{
    std::unique_ptr<InstallXpress_Unzip_Context_t> ctx(static_cast<InstallXpress_Unzip_Context_t*>(param));
    CMainFrame* frame = _sglMainFrame;
    if (ctx && frame) {
        // InstallZip reports completion on every path, so the UI thread joins this thread.
        frame->InstallZip(ctx->nResourceID, ctx->strUnzipDir, ctx->nNotifyID);
    }
    return 0;
}

void CMainFrame::PublishUnzipDone(bool ok, int notifyId)
{
    HWND hWnd = this->GetHWND();
    m_asyncState.PublishUnzipDone(ok, notifyId, [hWnd, ok, notifyId]() {
        return ::PostMessage(hWnd, WM_INSTALLPROGRES_MSG, ok ? (WPARAM)notifyId : 0, ok ? (LPARAM)-1 : (LPARAM)-2) != FALSE;
    });
}

// Every FilePathUnzip form ends here. On the UI thread the extraction starts now; on the
// PrepareInstall worker it waits in m_pendingUnzip until the worker returns (DrainCompletedWorkers);
// from any other thread, while another extraction is queued or running, or for an archive file
// (not implemented), it is refused and nothing is started or recorded.
int CMainFrame::SubmitUnzipRequest(const installxpress::UnzipRequest& request)
{
    installxpress::UnzipCaller caller;
    caller.onUiThread = IsOnUiThread();
    caller.onPrepareWorker = !caller.onUiThread && m_prepareThreadId.load() == ::GetCurrentThreadId();
    caller.extractionThreadOpen = caller.onUiThread && m_hUnzipThread != NULL;
    installxpress::UnzipSubmitResult result = installxpress::SubmitUnzipRequest(
        request, caller, m_pendingUnzip, m_bUnzipRunning,
        [this](const installxpress::UnzipRequest& r) { return LaunchUnzipThread(r); });
    switch (result) {
    case installxpress::UnzipSubmitResult::Started:
        return 0;
    case installxpress::UnzipSubmitResult::Queued:
        APPLOG(Log::LOG_TRACE)("UnzipFileAsync: queued until PrepareInstall returns\n");
        return 0;
    default:
        if (!request.archiveFile) {
            APPLOG(Log::LOG_ERROR)("UnzipFileAsync: request refused (%s thread, extraction %s)\n",
                caller.onUiThread ? "UI" : (caller.onPrepareWorker ? "PrepareInstall" : "other"),
                (m_bUnzipRunning.load() || m_pendingUnzip.HasPending()) ? "busy" : "idle");
        }
        return -1;
    }
}

// UI thread, with m_bUnzipRunning already set (StartUnzipRequest): creates the extraction thread
// for a supported request. False, with nothing started, when a resource is missing or the thread
// cannot be created.
bool CMainFrame::LaunchUnzipThread(const installxpress::UnzipRequest& request)
{
    if (request.singleResource) {
        const InstallXpress_UnzipJob& job = request.jobs.front();
        if (0 == FindResource(m_PaintManager.GetResourceDll(), MAKEINTRESOURCE(job.resourceID), _T("INSTALLSOFT")))
            return false;
        InstallXpress_Unzip_Context_t* ctx(new InstallXpress_Unzip_Context_t{});
        ctx->nResourceID = job.resourceID;
        ctx->strUnzipDir = job.unzipDir;
        ctx->nNotifyID = request.notifyId;

        m_progressQueue.Reset();
        HANDLE h = (HANDLE)_beginthreadex(NULL, 0, &CMainFrame::InstallThread, ctx, 0, NULL);
        if (h == NULL) {
            delete ctx;
            return false;
        }
        m_hUnzipThread = h;
        UpdateWorkerPollTimer();
        return true;
    }

    // Pre-load all resources on the main thread (thread-safe access to m_resHandlerMap)
    std::vector<ResourceHandler*> resources;
    resources.reserve(request.jobs.size());
    for (const InstallXpress_UnzipJob& job : request.jobs) {
        ResourceHandler* r = LoadResourceFile(job.resourceID, _T("INSTALLSOFT"));
        if (r == nullptr) {
            APPLOG(Log::LOG_ERROR)("UnzipFileAsync: resource %u not found\n", job.resourceID);
            return false;
        }
        resources.push_back(r);
    }

    // Dispatch to parallel extractor via a single coordinating thread
    struct CoordCtx {
        CMainFrame* frame;
        std::vector<ResourceHandler*> resources;
        std::vector<InstallXpress_UnzipJob> jobs;
    };
    auto* coord = new CoordCtx{ this, resources, request.jobs };

    m_progressQueue.Reset();
    HANDLE h = (HANDLE)_beginthreadex(NULL, 0, [](void* p) -> unsigned {
        auto* c = static_cast<CoordCtx*>(p);
        c->frame->InstallZipParallel(c->resources, c->jobs);
        delete c;
        return 0;
    }, coord, 0, NULL);
    if (h == NULL) {
        delete coord;
        return false;
    }
    m_hUnzipThread = h;
    UpdateWorkerPollTimer();
    return true;
}

int  CMainFrame::UnzipFileAsync(unsigned resourceId, const std::wstring& strUnzipDir, int nNotifyID)
{
	if (0 == FindResource(m_PaintManager.GetResourceDll(), MAKEINTRESOURCE(resourceId), _T("INSTALLSOFT")))
		return -1;
    installxpress::UnzipRequest request;
    InstallXpress_UnzipJob job;
    job.resourceID = resourceId;
    job.unzipDir = strUnzipDir;
    request.jobs.push_back(job);
    request.singleResource = true;
    request.notifyId = nNotifyID;
    return SubmitUnzipRequest(request);
}

// Extracting an archive file has no implementation: refused before any flag is set or thread
// started, so the window can still close.
int CMainFrame::UnzipFileAsync(const std::wstring& strZipFile, const std::wstring& strUnzipDir, int nNotifyID)
{
    installxpress::UnzipRequest request;
    request.archiveFile = true;
    request.notifyId = nNotifyID;
    APPLOG(Log::LOG_ERROR)("UnzipFileAsync: extracting archive file %s to %s is not supported\n",
        UnicodeToUtf8(strZipFile).c_str(), UnicodeToUtf8(strUnzipDir).c_str());
    return SubmitUnzipRequest(request);
}

int CMainFrame::UnzipFileAsync(const std::vector<UINT>& resourceIDs, const std::wstring& strUnzipDir, const std::vector<std::wstring>& skipPrefixes)
{
    std::vector<InstallXpress_UnzipJob> jobs;
    jobs.reserve(resourceIDs.size());
    for (UINT id : resourceIDs) {
        InstallXpress_UnzipJob job;
        job.resourceID = id;
        job.unzipDir = strUnzipDir;
        job.skipPrefixes = skipPrefixes;
        jobs.push_back(job);
    }
    return UnzipFileAsync(jobs);
}

int CMainFrame::UnzipFileAsync(const std::vector<InstallXpress_UnzipJob>& jobs)
{
    if (jobs.empty()) {
        APPLOG(Log::LOG_ERROR)("UnzipFileAsync: empty unzip job list\n");
        return -1;
    }
    installxpress::UnzipRequest request;
    request.jobs = jobs;
    return SubmitUnzipRequest(request);
}

void CMainFrame::InstallZip(const std::vector<UINT>& resourceIDs, const std::wstring& strUnzipDir, const std::vector<std::wstring>& skipPrefixes)
{
    InvokeOnUiThread([this]() { if (m_pProgress) m_pProgress->SetValue(0); });
    bool bInstallFinish = true;
    for (UINT resourceID : resourceIDs) {
        ResourceHandler* pInstallContent = LoadResourceFile(resourceID, _T("INSTALLSOFT"));
        if (pInstallContent == NULL) {
            bInstallFinish = false;
            break;
        }
        CUnZip7z unzip7z;
        int ret = unzip7z.unzip_7z_file(pInstallContent, strUnzipDir, this->GetHWND(), WM_INSTALLPROGRES_MSG, (int)resourceID, skipPrefixes);
        if (ret != 0) {
            APPLOG(Log::LOG_ERROR)("\n---Install: 解压失败 ret:%d---\n", ret);
            bInstallFinish = false;
            break;
        }
    }
    int lastNotifyID = resourceIDs.empty() ? 0 : (int)resourceIDs.back();
    HWND hWnd = this->GetHWND();
    m_asyncState.PublishUnzipDone(bInstallFinish, lastNotifyID, [hWnd, bInstallFinish, lastNotifyID]() {
        return ::PostMessage(hWnd, WM_INSTALLPROGRES_MSG, bInstallFinish ? (WPARAM)lastNotifyID : 0, bInstallFinish ? (LPARAM)-1 : (LPARAM)-2) != FALSE;
    });
}

void CMainFrame::InstallZip(UINT nResourceID, const std::wstring& strUnzipDir, int nNotifyID)
{
	InvokeOnUiThread([this]() { if (m_pProgress) m_pProgress->SetValue(0); });

    UINT uId[] = { nResourceID };
    bool bInstallFinish = true;
	for (unsigned i = 0; i < sizeof(uId) / sizeof(uId[0]); ++i) {
        DWORD dwSize = 0;
        ResourceHandler* pInstallContent = LoadResourceFile(uId[i], _T("INSTALLSOFT"));
        if (pInstallContent == NULL) {
            bInstallFinish = false;
            break;
        }
        CUnZip7z unzip7z;

		int ret = unzip7z.unzip_7z_file(pInstallContent, strUnzipDir, this->GetHWND(), WM_INSTALLPROGRES_MSG, nNotifyID);
        if (ret == 0) 
			continue;
        APPLOG(Log::LOG_ERROR)("\n---Install: 解压失败 ret:%d---\n", ret);
		bInstallFinish = false;
		break;
	}
	HWND hWnd = this->GetHWND();
	m_asyncState.PublishUnzipDone(bInstallFinish, nNotifyID, [hWnd, bInstallFinish, nNotifyID]() {
		return ::PostMessage(hWnd, WM_INSTALLPROGRES_MSG, bInstallFinish ? (WPARAM)nNotifyID : 0, bInstallFinish ? (LPARAM)-1 : (LPARAM)-2) != FALSE;
	});
}

void CMainFrame::InstallSetup()
{	
	if (m_pProgress && m_pProgress->IsVisible()) {
		SetTimer(this->GetHWND(), WMPROGRESS_TIMER, PORGRESSSHOWSEPLEN, 0);
	}
}

ResourceHandler* CMainFrame::LoadResourceFile(UINT uId, LPCTSTR lpType)
{
	std::lock_guard<std::mutex> lock(m_resMutex);
	auto iter = m_resHandlerMap.find(uId);
	if (iter != m_resHandlerMap.end())
		return iter->second;
	ResourceHandler* handler = new ResourceHandler(m_PaintManager.GetResourceDll(), MAKEINTRESOURCE(uId), lpType);
	if (handler->GetData() == NULL) {
		delete handler;
		return NULL;
	}
	m_resHandlerMap.insert(std::make_pair(uId, handler));
	return handler;
}

void CMainFrame::InstallZipParallel(
    const std::vector<ResourceHandler*>& resources,
    const std::vector<UINT>& resourceIDs,
    const std::wstring& strUnzipDir,
    const std::vector<std::wstring>& skipPrefixes)
{
    std::vector<InstallXpress_UnzipJob> jobs;
    jobs.reserve(resourceIDs.size());
    for (UINT id : resourceIDs) {
        InstallXpress_UnzipJob job;
        job.resourceID = id;
        job.unzipDir = strUnzipDir;
        job.skipPrefixes = skipPrefixes;
        jobs.push_back(job);
    }
    InstallZipParallel(resources, jobs);
}

void CMainFrame::InstallZipParallel(
    const std::vector<ResourceHandler*>& resources,
    const std::vector<InstallXpress_UnzipJob>& jobs)
{
    if (resources.empty() || resources.size() != jobs.size()) {
        APPLOG(Log::LOG_ERROR)("InstallZipParallel: %u resources for %u jobs\n", (unsigned)resources.size(), (unsigned)jobs.size());
        PublishUnzipDone(false, 0);
        return;
    }

    // Always use the last resource ID from the original list as the completion notifyID
    // so Lua's OnUnzipProgress receives a deterministic value regardless of thread ordering.
    const UINT completionNotifyID = jobs.back().resourceID;

    // At most kMaxParallelUnzip archives extract at once. SzArEx_Extract keeps a whole solid
    // block of its archive in memory (up to the packer's -ms=64m) besides the LZMA2 dictionary,
    // and every worker writes to the same disk, so an installer with many component archives
    // must not start them all together. Workers take a slot in the order they were started;
    // a script that lists the biggest archive first keeps it from being the last to finish.
    // Without a semaphore (CreateSemaphore failed) all archives extract at once, as before.
    const LONG kMaxParallelUnzip = 3;

    // What the workers read lives on the heap, shared with each of them, and RunParallelWorkers
    // returns only once every worker has finished, even when waiting on a thread handle fails.
    struct ParallelUnzipInput {
        std::vector<ResourceHandler*> resources;
        std::vector<InstallXpress_UnzipJob> jobs;
        HWND hWnd;
    };
    auto input = std::make_shared<const ParallelUnzipInput>(ParallelUnzipInput{ resources, jobs, this->GetHWND() });
    installxpress::ParallelRunResult run = installxpress::RunParallelWorkers(jobs.size(), kMaxParallelUnzip,
        [input](size_t index) -> bool {
            const InstallXpress_UnzipJob& job = input->jobs[index];
            CUnZip7z unzip;
            int ret = unzip.unzip_7z_file(
                input->resources[index], job.unzipDir,
                input->hWnd, WM_INSTALLPROGRES_MSG,
                job.resourceID, job.skipPrefixes);
            if (ret != 0) {
                APPLOG(Log::LOG_ERROR)("InstallZipParallel: extraction failed for resource %u (ret=%d)\n", job.resourceID, ret);
                return false;
            }
            return true;
        });
    if (run.startFailures > 0) {
        APPLOG(Log::LOG_ERROR)("InstallZipParallel: %u extraction threads could not be created\n", (unsigned)run.startFailures);
    }
    if (run.threadWaitFailed) {
        APPLOG(Log::LOG_ERROR)("InstallZipParallel: waiting on an extraction thread failed; waited for every worker to finish\n");
    }

    // Publish completion ONLY after every worker has finished, so the UI thread joining
    // m_hUnzipThread guarantees zero lingering extraction work.
    PublishUnzipDone(run.ok, (int)completionNotifyID);
}

void CMainFrame::SplitStringW(const WCHAR *pSrc, WCHAR chMark, std::vector<std::wstring> &vecStrings, BOOL bOnce)
{
	vecStrings.clear();

	if (!pSrc)
		return;

	const WCHAR *pFront = pSrc;
	const WCHAR *pBack = pSrc;
	const WCHAR *pEnd = pSrc + (wcslen(pSrc) - 1);

	if (FALSE == bOnce)
	{
		for (; pBack <= pEnd; ++pBack)
		{
			if (*pBack == chMark)
			{
				vecStrings.push_back(std::wstring(pFront, pBack - pFront));
				pFront = pBack + 1;
			}
			else if (pBack == pEnd)
			{
				vecStrings.push_back(pFront);
				break;
			}
		}
	}
	else
	{
		for (; pBack <= pEnd; ++pBack)
		{
			if (*pBack == chMark)
			{
				vecStrings.push_back(std::wstring(pFront, pBack - pFront));
				pFront = pBack + 1;
				vecStrings.push_back(pFront);
				break;
			}
		}
	}
}
