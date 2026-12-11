#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#ifndef NTDDI_VERSION
#define NTDDI_VERSION 0x0A000003
#endif
#include <windows.h>
#include <commctrl.h>
#include <shellapi.h>
#include <windowsx.h>
#include <wincodec.h>
#include <uxtheme.h>
#include "TrainerCore.hpp"
#include <array>
#include <memory>

using trainer::Json;
namespace fs = std::filesystem;
namespace {
constexpr UINT kTick = 1, kAckTickTimer = 2, kTrayMessage = WM_APP + 1;
constexpr UINT kRefreshMilliseconds = 200;
constexpr UINT kAckPollMilliseconds = 50;
constexpr char kVersion[] = "0.4.4";
constexpr int kF5 = 1, kF6 = 2;
constexpr ULONGLONG kHotkeyDuplicateWindowMs = 180;
constexpr COLORREF kBackground = RGB(10,16,22), kText = RGB(229,233,236), kMuted = RGB(164,173,181), kTeal = RGB(79,222,207);
constexpr COLORREF kBannerBackground = RGB(18,31,38);
constexpr int kBannerTop = 149, kBannerHeight = 36, kTabsTop = 197, kPageTop = 232, kFooterReserve = 72;

std::wstring wide(const std::string& s) {
    if (s.empty()) return {};
    int n=MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,s.data(),static_cast<int>(s.size()),nullptr,0);
    if (n<=0) return L"无法显示的 UTF-8 文本";
    std::wstring out(static_cast<std::size_t>(n),L'\0');
    MultiByteToWideChar(CP_UTF8,MB_ERR_INVALID_CHARS,s.data(),static_cast<int>(s.size()),out.data(),n); return out;
}
std::string utf8(const std::wstring& s) {
    if (s.empty()) return {};
    int n=WideCharToMultiByte(CP_UTF8,WC_ERR_INVALID_CHARS,s.data(),static_cast<int>(s.size()),nullptr,0,nullptr,nullptr);
    if (n<=0) return {};
    std::string out(static_cast<std::size_t>(n),'\0');
    WideCharToMultiByte(CP_UTF8,WC_ERR_INVALID_CHARS,s.data(),static_cast<int>(s.size()),out.data(),n,nullptr,nullptr); return out;
}
std::wstring windowText(HWND window) {
    int n=GetWindowTextLengthW(window); std::wstring text(static_cast<std::size_t>(n)+1,L'\0');
    GetWindowTextW(window,text.data(),n+1); text.resize(static_cast<std::size_t>(n)); return text;
}
void setText(HWND window,const std::wstring& text) { if (window && windowText(window)!=text) SetWindowTextW(window,text.c_str()); }
std::wstring valueText(const Json& data,const char* key) { return wide(trainer::numberText(trainer::item(data,key))); }
bool boolMember(const Json& data,const char* key) { return trainer::yes(trainer::item(data,key)); }
std::wstring messageText(const Json& data,const char* key,const wchar_t* fallback) { return wide(trainer::text(data,key,utf8(fallback))); }
fs::path configDirectory() {
    DWORD n=GetEnvironmentVariableW(L"LOCALAPPDATA",nullptr,0);
    if (n) { std::wstring s(n,L'\0'); GetEnvironmentVariableW(L"LOCALAPPDATA",s.data(),n); s.resize(n-1); return fs::path(s)/L"PukeyGoddessTrainer"; }
    return fs::temp_directory_path()/L"PukeyGoddessTrainer";
}

enum Id {
    Allow=100,Collapse,Quit,ToggleHidden,ToggleExpanded,TrayShow,
    CoinsCurrent=200,CoinsEdit,CoinsApply,CoinsReason,
    Drinks=220,AlcoholEdit,AlcoholApply,AlcoholReason,
    HandCurrent=240,Cards,CardCount,GiveCard,CardsReason,
    CardMax=260,CardMaxReason,CardBoost,CardBoostReason,CardUnlock,CardUnlockReason,
    HandLimitCurrent=280,HandLimitEdit,HandLimitApply,HandLimitReason,
    PlayerLPCurrent=300,PlayerLPEdit,PlayerLPApply,PlayerLPReason,
    PlayerAlcoholCurrent=320,PlayerAlcoholEdit,PlayerAlcoholApply,
    OpponentAlcoholCurrent=330,OpponentAlcoholEdit,OpponentAlcoholApply,AlcoholMaxReason,
    GlassReadings=350,GlassesReason,
    Rules=400,RuleStatus,RuleAdd,RuleRemove,RuleCatalog,RuleFields,RuleValue,RuleValueApply,RuleCurrent,RuleNote,
    Levels=450,LevelApply,LevelReason
};
struct Choice { Json id; std::wstring name; };
struct Combo {
    HWND window=nullptr;
    std::vector<Choice> entries;
    Json selected() const {
        int at=static_cast<int>(SendMessageW(window,CB_GETCURSEL,0,0));
        return at>=0 && static_cast<std::size_t>(at)<entries.size() ? entries[static_cast<std::size_t>(at)].id : Json();
    }
    void sync(const Json& source,bool numeric=false,bool drinks=false) {
        std::vector<Choice> next;
        if (source.is_array()) for (const auto& entry : source) {
            const auto& id=trainer::item(entry,"id");
            if (numeric ? !trainer::integer(id,INT32_MIN,INT32_MAX) : !trainer::identifier(id,256)) continue;
            auto name=trainer::text(entry,"name"); if (name.empty()) continue;
            if (drinks) {
                auto slot=trainer::text(id);
                std::string label=slot=="left" ? "左杯" : slot=="center" ? "中杯" : slot=="right" ? "右杯" : "";
                if (label.empty()) continue;
                if (name.rfind(label,0)!=0) name=label+" · "+name;
            }
            bool duplicate=false; for (const auto& old:next) if (old.id==id) duplicate=true;
            if (!duplicate) next.push_back({id,wide(name)});
        }
        bool same=next.size()==entries.size();
        for (std::size_t i=0;same && i<next.size();++i) same=next[i].id==entries[i].id && next[i].name==entries[i].name;
        if (same) return;
        Json keep=selected(); int chosen=0;
        SendMessageW(window,WM_SETREDRAW,FALSE,0); SendMessageW(window,CB_RESETCONTENT,0,0);
        entries=std::move(next);
        for (std::size_t i=0;i<entries.size();++i) {
            SendMessageW(window,CB_ADDSTRING,0,reinterpret_cast<LPARAM>(entries[i].name.c_str()));
            if (entries[i].id==keep) chosen=static_cast<int>(i);
        }
        if (!entries.empty()) SendMessageW(window,CB_SETCURSEL,static_cast<WPARAM>(chosen),0);
        SendMessageW(window,WM_SETREDRAW,TRUE,0); InvalidateRect(window,nullptr,TRUE);
    }
};
struct ControlPosition { HWND window; int x,y,width,height; };
struct Page { HWND window=nullptr; std::vector<ControlPosition> controls; int contentHeight=0,scroll=0; };

template<class T> struct ComOwner {
    T* value=nullptr;
    ~ComOwner() { if(value) value->Release(); }
    T** out() { return &value; }
    T* operator->() const { return value; }
};
// The only pixels read by this helper belong to the supplied, owned HWND.
// It never asks for the desktop/screen DC or enumerates other applications.
bool saveOwnWindowPng(HWND window,const fs::path& path,std::string& error) {
    RECT rect{}; if(!IsWindow(window) || !GetClientRect(window,&rect) || rect.right<=0 || rect.bottom<=0) { error="invalid own HWND"; return false; }
    HDC source=GetDC(window); if(!source) { error="own HWND GetDC failed"; return false; }
    HDC memory=CreateCompatibleDC(source); HBITMAP bitmap=CreateCompatibleBitmap(source,rect.right,rect.bottom);
    ReleaseDC(window,source);
    if(!memory || !bitmap) { if(memory) DeleteDC(memory); if(bitmap) DeleteObject(bitmap); error="own bitmap allocation failed"; return false; }
    HGDIOBJ old=SelectObject(memory,bitmap); PatBlt(memory,0,0,rect.right,rect.bottom,BLACKNESS);
    BOOL printed=PrintWindow(window,memory,PW_CLIENTONLY);
    if(!printed) SendMessageW(window,WM_PRINT,reinterpret_cast<WPARAM>(memory),PRF_CLIENT|PRF_CHILDREN|PRF_ERASEBKGND);
    SelectObject(memory,old); DeleteDC(memory);
    HRESULT initialized=CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED);
    bool uninitialize=SUCCEEDED(initialized),saved=false;
    {
        ComOwner<IWICImagingFactory> factory; ComOwner<IWICBitmap> image;
        ComOwner<IWICStream> stream; ComOwner<IWICBitmapEncoder> encoder; ComOwner<IWICBitmapFrameEncode> frame;
        ComOwner<IWICFormatConverter> converted;
        HRESULT hr=CoCreateInstance(CLSID_WICImagingFactory,nullptr,CLSCTX_INPROC_SERVER,IID_IWICImagingFactory,reinterpret_cast<void**>(factory.out()));
        if(SUCCEEDED(hr)) hr=factory->CreateBitmapFromHBITMAP(bitmap,nullptr,WICBitmapIgnoreAlpha,image.out());
        if(SUCCEEDED(hr)) hr=factory->CreateStream(stream.out());
        if(SUCCEEDED(hr)) hr=stream->InitializeFromFilename(path.c_str(),GENERIC_WRITE);
        if(SUCCEEDED(hr)) hr=factory->CreateEncoder(GUID_ContainerFormatPng,nullptr,encoder.out());
        if(SUCCEEDED(hr)) hr=encoder->Initialize(stream.value,WICBitmapEncoderNoCache);
        if(SUCCEEDED(hr)) hr=encoder->CreateNewFrame(frame.out(),nullptr);
        if(SUCCEEDED(hr)) hr=frame->Initialize(nullptr);
        if(SUCCEEDED(hr)) hr=frame->SetSize(static_cast<UINT>(rect.right),static_cast<UINT>(rect.bottom));
        WICPixelFormatGUID format=GUID_WICPixelFormat24bppBGR;
        if(SUCCEEDED(hr)) hr=frame->SetPixelFormat(&format);
        if(SUCCEEDED(hr)) hr=factory->CreateFormatConverter(converted.out());
        if(SUCCEEDED(hr)) hr=converted->Initialize(image.value,format,WICBitmapDitherTypeNone,nullptr,0,WICBitmapPaletteTypeCustom);
        if(SUCCEEDED(hr)) hr=frame->WriteSource(converted.value,nullptr);
        if(SUCCEEDED(hr)) hr=frame->Commit();
        if(SUCCEEDED(hr)) hr=encoder->Commit();
        saved=SUCCEEDED(hr); if(!saved) error="own-window PNG HRESULT "+std::to_string(static_cast<long>(hr));
    }
    if(uninitialize) CoUninitialize();
    DeleteObject(bitmap); return saved;
}

class App {
    HINSTANCE instance_;
    trainer::IpcClient ipc_;
    trainer::State state_;
    trainer::Toggles toggles_;
    HWND expanded_=nullptr,pill_=nullptr,tabs_=nullptr,allow_=nullptr,glassBanner_=nullptr;
    std::array<Page,4> pages_;
    std::map<int,HWND> controls_;
    Combo drinks_,cards_,rules_,fields_,levels_;
    HFONT font_=nullptr,bold_=nullptr,titleFont_=nullptr,pillFont_=nullptr,pillValueFont_=nullptr,small_=nullptr;
    HBRUSH brush_=nullptr,editBrush_=nullptr,bannerBrush_=nullptr;
    UINT dpi_=96;
    bool expanded=false,hidden=false,allowed=true,programmaticMove_=false,quitting_=false,dragging_=false,dragMoved_=false;
    POINT anchor_{8,8},dragStart_{},dragOrigin_{};
    HWND previousForeground_=nullptr;
    bool f5_=false,f6_=false;
    DWORD f5Error_=0,f6Error_=0;
    NOTIFYICONDATAW tray_{};
    std::wstring result_=L"操作结果以游戏确认或失败原因显示",connection_=L"等待游戏连接";
    bool resultError_=false;
    std::array<std::wstring,3> glasses_{{L"左 —",L"中 —",L"右 —"}};
    std::wstring ruleFieldKey_;
    int currentPage_=0;
    bool uiTest_=false;
    std::array<ULONGLONG,2> lastHotkey_{{0,0}};
    std::size_t transitionCount_=0,ignoredHotkeys_=0;

    int S(int value) const { return MulDiv(value,static_cast<int>(dpi_),96); }
    void enable(int id,bool value) { auto i=controls_.find(id); if(i!=controls_.end()) EnableWindow(i->second,value); }
    void label(int id,const std::wstring& value) { auto i=controls_.find(id); if(i!=controls_.end()) setText(i->second,value); }
    std::string input(int id) { return utf8(windowText(controls_.at(id))); }
    void setResult(const std::wstring& value,bool error) { result_=value; resultError_=error; InvalidateRect(expanded_,nullptr,FALSE); }
    std::wstring gate() const {
        if (!state_.connected) return L"游戏连接不可用；等待读取新的状态";
        if (!allowed) return L"已暂停修改；请打开顶部“允许修改”";
        if (ipc_.busy()) return L"正在等待上一项操作确认";
        return {};
    }
    bool available(const std::string& key) const { return state_.connected && allowed && !ipc_.busy() && trainer::feature(state_.data,key); }
    const Json& selectedRule() const { return trainer::findEntry(trainer::item(state_.data,"rules"),rules_.selected()); }
    const Json& selectedField() const { return trainer::findEntry(trainer::item(selectedRule(),"fields"),fields_.selected()); }
    void reason(int id,bool ready,const std::wstring& yes,const std::wstring& no) {
        auto stopped=gate(); label(id,stopped.empty() ? (ready ? yes : no) : stopped);
    }
    HWND control(int page,int id,const wchar_t* type,const std::wstring& text,DWORD style,int x,int y,int width,int height) {
        HWND window=CreateWindowExW((std::wstring(type)==L"EDIT") ? WS_EX_CLIENTEDGE : 0,type,text.c_str(),
            WS_CHILD|WS_VISIBLE|style,S(x),S(y),S(width),S(height),pages_[static_cast<std::size_t>(page)].window,
            reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)),instance_,nullptr);
        if (!window) throw std::runtime_error("CreateWindowEx control failed");
        SendMessageW(window,WM_SETFONT,reinterpret_cast<WPARAM>(font_),TRUE);
        pages_[static_cast<std::size_t>(page)].controls.push_back({window,x,y,width,height});
        if (id) controls_[id]=window;
        return window;
    }
    void heading(int page,const std::wstring& title,int y) {
        HWND labelWindow=control(page,0,L"STATIC",title,SS_LEFT|SS_NOPREFIX,16,y,480,24);
        SendMessageW(labelWindow,WM_SETFONT,reinterpret_cast<WPARAM>(bold_),TRUE);
    }
    void textLabel(int page,int id,const std::wstring& text,int x,int y,int width=480,int height=30) {
        control(page,id,L"STATIC",text,SS_LEFT|SS_NOPREFIX,x,y,width,height);
    }
    void edit(int page,int id,const wchar_t* cue,int x,int y,int width=110,const wchar_t* value=L"") {
        auto window=control(page,id,L"EDIT",value,WS_TABSTOP|ES_AUTOHSCROLL,x,y,width,26);
        SendMessageW(window,EM_SETCUEBANNER,FALSE,reinterpret_cast<LPARAM>(cue));
        SendMessageW(window,EM_SETLIMITTEXT,64,0);
    }
    void button(int page,int id,const wchar_t* name,int x,int y,int width=90) { control(page,id,L"BUTTON",name,WS_TABSTOP|BS_PUSHBUTTON,x,y,width,28); }
    void checkbox(int page,int id,const wchar_t* name,int y) {
        HWND window=control(page,id,L"BUTTON",name,WS_TABSTOP|BS_AUTOCHECKBOX,16,y,480,26);
        // Native themed checkboxes ignore WM_CTLCOLOR text colors. Use their
        // classic native renderer so the dark panel's white labels stay legible.
        SetWindowTheme(window,L"",L"");
    }
    void combo(int page,int id,Combo& target,int x,int y,int width=280) {
        target.window=control(page,id,L"COMBOBOX",L"",WS_TABSTOP|CBS_DROPDOWNLIST|CBS_HASSTRINGS|WS_VSCROLL,x,y,width,210);
        SendMessageW(target.window,CB_SETDROPPEDWIDTH,S(std::max(width,420)),0);
    }
    void buildControls() {
        heading(0,L"鬼币设定",10); textLabel(0,CoinsCurrent,L"当前鬼币：—",16,40,200,22);
        edit(0,CoinsEdit,L"0–2147483647",230,36,150); button(0,CoinsApply,L"设定鬼币",390,35,100); textLabel(0,CoinsReason,L"",16,70,480,32);
        heading(0,L"逐杯调酒",112); combo(0,Drinks,drinks_,16,145,245); edit(0,AlcoholEdit,L"-99–99",272,145,88);
        button(0,AlcoholApply,L"设定度数",374,144,116); textLabel(0,AlcoholReason,L"",16,180,480,36);
        heading(0,L"给卡",225); textLabel(0,HandCurrent,L"当前手牌：—",16,255,470,22);
        combo(0,Cards,cards_,16,283,267); edit(0,CardCount,L"1–99",294,283,70,L"1"); button(0,GiveCard,L"给卡",377,282,113);
        textLabel(0,CardsReason,L"数量为本次新增张数",16,318,480,36);
        heading(0,L"卡牌强化",365); checkbox(0,CardMax,L"全部卡牌满级",398); textLabel(0,CardMaxReason,L"",34,430,456,40);
        textLabel(0,0,L"关闭仅停止后续自动升级；已获得等级不会回降。",34,472,456,34);
        checkbox(0,CardBoost,L"概率 100% · 错乱之钟女神双杯",515); textLabel(0,CardBoostReason,L"",34,547,456,42);
        checkbox(0,CardUnlock,L"解除卡牌醉酒度限制",599); textLabel(0,CardUnlockReason,L"",34,631,456,42);
        heading(0,L"手牌上限",689); textLabel(0,HandLimitCurrent,L"当前有效上限：—",16,722,210,23);
        edit(0,HandLimitEdit,L"1–1000",230,718,130); button(0,HandLimitApply,L"设定上限",374,717,116);
        textLabel(0,HandLimitReason,L"",16,756,480,38); pages_[0].contentHeight=810;

        heading(1,L"生命 LP（仅玩家）",10); textLabel(1,PlayerLPCurrent,L"玩家 LP 上限：—",16,45,220,22);
        edit(1,PlayerLPEdit,L"1–1000000",240,40,130); button(1,PlayerLPApply,L"设定生命",383,39,107);
        textLabel(1,PlayerLPReason,L"",16,78,480,42);
        heading(1,L"双方酒精耐受",138); textLabel(1,PlayerAlcoholCurrent,L"玩家耐受上限：—",16,174,220,22);
        edit(1,PlayerAlcoholEdit,L"1–1000000",240,169,130); button(1,PlayerAlcoholApply,L"设定玩家",383,168,107);
        textLabel(1,OpponentAlcoholCurrent,L"女神耐受上限：—",16,215,220,22);
        edit(1,OpponentAlcoholEdit,L"1–1000000",240,210,130); button(1,OpponentAlcoholApply,L"设定女神",383,209,107);
        textLabel(1,AlcoholMaxReason,L"",16,249,480,42);
        heading(1,L"查看三杯",311); textLabel(1,0,L"实时有效度数，不消耗卡牌；收起胶囊继续显示。",16,346,480,40);
        textLabel(1,GlassReadings,L"左杯：—\r\n中杯：—\r\n右杯：—",16,393,480,82);
        textLabel(1,GlassesReason,L"",16,483,480,38); pages_[1].contentHeight=540;

        heading(2,L"女神规则",10); combo(2,Rules,rules_,16,45,474); textLabel(2,RuleStatus,L"",16,82,480,40);
        button(2,RuleAdd,L"开启规则",16,132,143); button(2,RuleRemove,L"移除规则",172,132,143); button(2,RuleCatalog,L"读取全部规则",328,132,162);
        heading(2,L"当前规则数值",189); combo(2,RuleFields,fields_,16,225,240); edit(2,RuleValue,L"数值",268,225,100);
        button(2,RuleValueApply,L"设定数值",381,224,109); textLabel(2,RuleCurrent,L"",16,265,480,70);
        textLabel(2,RuleNote,L"只有已生效且完成核验的字段才能修改。",16,353,480,130); pages_[2].contentHeight=510;

        heading(3,L"随时选关",10); textLabel(3,0,L"切换会重开目标关；存档或切场时排队",16,47,480,32);
        combo(3,Levels,levels_,16,94,320); button(3,LevelApply,L"切换关卡",350,93,140);
        textLabel(3,LevelReason,L"",16,138,480,110);
        textLabel(3,0,L"是否可用严格以游戏发布的 level 能力为准。\r\n请求排队或执行结果以游戏返回的确认显示。",16,273,480,100);
        pages_[3].contentHeight=400;
    }
    void fonts() {
        auto make=[&](int size,int weight) { return CreateFontW(-MulDiv(size,static_cast<int>(dpi_),72),0,0,0,weight,FALSE,FALSE,FALSE,
            DEFAULT_CHARSET,OUT_DEFAULT_PRECIS,CLIP_DEFAULT_PRECIS,CLEARTYPE_QUALITY,DEFAULT_PITCH|FF_DONTCARE,L"Microsoft YaHei UI"); };
        font_=make(10,FW_NORMAL); bold_=make(12,FW_SEMIBOLD); titleFont_=make(24,FW_BOLD); pillFont_=make(14,FW_BOLD); pillValueFont_=make(10,FW_SEMIBOLD); small_=make(9,FW_NORMAL);
    }
    void scroll(Page& page,int position) {
        RECT box{}; GetClientRect(page.window,&box); int visible=box.bottom;
        int maximum=std::max(0,S(page.contentHeight)-visible); page.scroll=std::clamp(position,0,maximum);
        SCROLLINFO info{sizeof(info),SIF_RANGE|SIF_PAGE|SIF_POS,0,std::max(0,S(page.contentHeight)-1),static_cast<UINT>(visible),page.scroll,0};
        SetScrollInfo(page.window,SB_VERT,&info,TRUE);
        for (const auto& child:page.controls) MoveWindow(child.window,S(child.x),S(child.y)-page.scroll,S(child.width),S(child.height),TRUE);
        InvalidateRect(page.window,nullptr,TRUE);
    }
    void revealFocusedControl() {
        if(!expanded || hidden) return;
        HWND focus=GetFocus(); auto& page=pages_[static_cast<std::size_t>(currentPage_)];
        if(!focus || !IsChild(page.window,focus)) return;
        RECT field{},client{}; GetWindowRect(focus,&field); MapWindowPoints(nullptr,page.window,reinterpret_cast<POINT*>(&field),2); GetClientRect(page.window,&client);
        if(field.top<S(4)) scroll(page,page.scroll+field.top-S(4));
        else if(field.bottom>client.bottom-S(4)) scroll(page,page.scroll+field.bottom-client.bottom+S(4));
    }
    void processNativeMessage(MSG& message) {
        if(!IsWindowVisible(expanded_) || !IsDialogMessageW(expanded_,&message)) { TranslateMessage(&message); DispatchMessageW(&message); }
        if(message.message==WM_KEYDOWN && message.wParam==VK_TAB) revealFocusedControl();
    }
    void layout() {
        RECT box{}; GetClientRect(expanded_,&box);
        MoveWindow(allow_,S(24),S(115),S(490),S(28),TRUE);
        MoveWindow(controls_[Collapse],box.right-S(58),S(22),S(32),S(30),TRUE);
        MoveWindow(glassBanner_,S(24),S(kBannerTop),box.right-S(48),S(kBannerHeight),TRUE);
        MoveWindow(tabs_,S(14),S(kTabsTop),box.right-S(28),S(30),TRUE);
        int height=std::max(0,static_cast<int>(box.bottom)-S(kPageTop+kFooterReserve));
        for (auto& page:pages_) { MoveWindow(page.window,S(14),S(kPageTop),box.right-S(28),height,TRUE); scroll(page,page.scroll); }
        HRGN region=CreateRoundRectRgn(0,0,box.right+1,box.bottom+1,S(24),S(24)); SetWindowRgn(expanded_,region,TRUE);
        RECT pill{}; GetClientRect(pill_,&pill); SetWindowRgn(pill_,CreateRoundRectRgn(0,0,pill.right+1,pill.bottom+1,S(72),S(72)),TRUE);
    }
    void saveAnchor() {
        if(uiTest_) return;
        std::string error; trainer::writeAtomic(configDirectory()/"ui.json",{{"anchor_x",anchor_.x},{"anchor_y",anchor_.y}},error);
    }
    void loadAnchor() {
        RECT work{}; SystemParametersInfoW(SPI_GETWORKAREA,0,&work,0); anchor_={work.left+S(6),work.top+S(8)};
        if(uiTest_) return;
        auto saved=trainer::readJson(configDirectory()/"ui.json");
        if(saved && trainer::integer(trainer::item(*saved,"anchor_x"),-100000,100000) && trainer::integer(trainer::item(*saved,"anchor_y"),-100000,100000))
            anchor_={(*saved)["anchor_x"].get<LONG>(),(*saved)["anchor_y"].get<LONG>()};
    }
    void place(HWND window,int width,int height) {
        RECT wanted{anchor_.x,anchor_.y,anchor_.x+S(width),anchor_.y+S(height)};
        MONITORINFO monitor{sizeof(monitor),{0,0,0,0},{0,0,0,0},0}; GetMonitorInfoW(MonitorFromRect(&wanted,MONITOR_DEFAULTTONEAREST),&monitor);
        int h=std::min(S(height),static_cast<int>(monitor.rcWork.bottom-monitor.rcWork.top)-S(12));
        int w=std::min(S(width),static_cast<int>(monitor.rcWork.right-monitor.rcWork.left)-S(12));
        anchor_.x=std::clamp(anchor_.x,monitor.rcWork.left+S(4),monitor.rcWork.right-w-S(4));
        anchor_.y=std::clamp(anchor_.y,monitor.rcWork.top+S(4),monitor.rcWork.bottom-h-S(4));
        programmaticMove_=true; SetWindowPos(window,HWND_TOPMOST,anchor_.x,anchor_.y,w,h,SWP_NOACTIVATE); programmaticMove_=false;
    }
    void restoreFocus(bool wasForeground) {
        if(uiTest_) { previousForeground_=nullptr; return; }
        if (wasForeground && previousForeground_ && IsWindow(previousForeground_) && IsWindowVisible(previousForeground_)) SetForegroundWindow(previousForeground_);
        previousForeground_=nullptr;
    }
    void publishStatus() {
        Json status={{"version",kVersion},{"pid",GetCurrentProcessId()},{"expanded",expanded},{"hidden",hidden},
            {"f5_registered",f5_},{"f6_registered",f6_},{"hotkeys_registered",f5_&&f6_},
            {"f5_error",f5_ ? "" : "RegisterHotKey error "+std::to_string(f5Error_)},
            {"f6_error",f6_ ? "" : "RegisterHotKey error "+std::to_string(f6Error_)},{"isolated_ui_test",uiTest_},
            {"state_refresh_ms",kRefreshMilliseconds},{"ack_poll_ms",kAckPollMilliseconds}};
        std::string error; trainer::writeAtomic(ipc_.directory()/"ui-status-windows.json",status,error);
    }
    void changePage() {
        currentPage_=std::clamp(static_cast<int>(SendMessageW(tabs_,TCM_GETCURSEL,0,0)),0,3);
        for (std::size_t n=0;n<pages_.size();++n) ShowWindow(pages_[n].window,static_cast<int>(n)==currentPage_ ? SW_SHOW : SW_HIDE);
    }
    void submit(Json request) {
        std::string message; bool sent=ipc_.submit(request,allowed,message); setResult(wide(message),!sent); refresh();
    }
    bool inputInteger(int id,std::int64_t low,std::int64_t high,std::int64_t& value,const wchar_t* message) {
        if (trainer::parseInteger(input(id),low,high,value)) return true;
        setResult(message,true);
        return false;
    }
    void updateRuleField() {
        const auto& rule=selectedRule(); fields_.sync(trainer::item(rule,"fields"));
        const auto& field=selectedField(); auto id=rules_.selected().dump()+"|"+fields_.selected().dump();
        if (trainer::finite(trainer::item(field,"value"))) {
            auto value=valueText(field,"value");
            if (ruleFieldKey_!=wide(id) || GetFocus()!=controls_[RuleValue]) setText(controls_[RuleValue],value);
            std::wstring info=L"当前数值："+value;
            if (boolMember(field,"integer")) info+=L"（整数）";
            if (trainer::finite(trainer::item(field,"min"))) info+=L"；最小 "+valueText(field,"min");
            if (trainer::finite(trainer::item(field,"max"))) info+=L"；最大 "+valueText(field,"max");
            label(RuleCurrent,info);
        } else {
            if (GetFocus()!=controls_[RuleValue]) setText(controls_[RuleValue],L"");
            label(RuleCurrent,L"所选规则当前没有已核验可调参数");
        }
        ruleFieldKey_=wide(id);
    }
    void updateGlasses() {
        std::array<std::wstring,3> full{{L"左杯：—",L"中杯：—",L"右杯：—"}};
        glasses_={{L"左 —",L"中 —",L"右 —"}}; int count=0;
        const auto& source=trainer::item(state_.data,"glasses");
        if (state_.connected && source.is_array()) for(const auto& glass:source) {
            auto slot=trainer::text(glass,"slot"); int n=slot=="left"?0:(slot=="center" || slot=="middle")?1:slot=="right"?2:-1;
            if (n<0) continue;
            auto value=trainer::item(glass,"effective_alcohol"); if(!trainer::finite(value)) value=trainer::item(glass,"alcohol");
            if(!trainer::finite(value)) continue;
            ++count; auto degree=wide(trainer::degrees(value));
            std::wstring shortName=n==0?L"左":n==1?L"中":L"右";
            glasses_[static_cast<std::size_t>(n)]=shortName+L" "+degree;
            auto name=wide(trainer::text(glass,"name")); full[static_cast<std::size_t>(n)]=shortName+L"杯："+(name.empty()?L"":name+L" · ")+degree;
        }
        label(GlassReadings,full[0]+L"\r\n"+full[1]+L"\r\n"+full[2]);
        // The fixed header and capsule use the same fresh effective readings.
        setText(glassBanner_,glasses_[0]+L"    ·    "+glasses_[1]+L"    ·    "+glasses_[2]);
        InvalidateRect(glassBanner_,nullptr,FALSE);
        label(GlassesReason,!state_.connected ? L"连接不可用，实时读数已清空" : count ? L"当前有 "+std::to_wstring(count)+L" 杯实际读数" : L"酒杯尚未摆上桌；等待发酒");
        InvalidateRect(pill_,nullptr,FALSE);
    }
    void refresh() {
        const auto& s=state_.data;
        if (state_.connected) {
            drinks_.sync(trainer::item(s,"drinks"),false,true); cards_.sync(trainer::item(s,"cards"));
            rules_.sync(trainer::item(s,"rules")); levels_.sync(trainer::item(s,"levels"),true); toggles_.sync(s);
        }
        updateRuleField();
        label(CoinsCurrent,L"当前鬼币："+valueText(s,"coins")); label(HandCurrent,L"当前手牌："+valueText(s,"hand_count")+L" 张");
        label(HandLimitCurrent,L"当前有效上限："+valueText(s,"hand_limit"));
        auto lp=trainer::finite(trainer::item(s,"player_max_lp")) ? valueText(s,"player_max_lp") : valueText(s,"player_max");
        label(PlayerLPCurrent,L"玩家 LP 上限："+lp); label(PlayerAlcoholCurrent,L"玩家耐受上限："+valueText(s,"player_alcohol_max"));
        label(OpponentAlcoholCurrent,L"女神耐受上限："+valueText(s,"opponent_alcohol_max"));
        for(int id:{CoinsEdit,CoinsApply}) enable(id,available("coins"));
        for(int id:{Drinks,AlcoholEdit,AlcoholApply}) enable(id,available("alcohol") && !drinks_.entries.empty());
        for(int id:{Cards,CardCount,GiveCard}) enable(id,available("cards") && !cards_.entries.empty());
        for(int id:{HandLimitEdit,HandLimitApply}) enable(id,available("hand_limit"));
        for(int id:{PlayerLPEdit,PlayerLPApply}) enable(id,available("max_health"));
        for(int id:{PlayerAlcoholEdit,PlayerAlcoholApply,OpponentAlcoholEdit,OpponentAlcoholApply}) enable(id,available("max_alcohol"));
        struct ToggleControl { int id,reason; const char* action; const char* message; };
        for(const auto& toggle:std::array<ToggleControl,3>{{{CardMax,CardMaxReason,"card_max","card_upgrades_message"},{CardBoost,CardBoostReason,"card_boost","card_boost_message"},{CardUnlock,CardUnlockReason,"card_alcohol_unlock","card_alcohol_unlock_message"}}}) {
            enable(toggle.id,available(toggle.action)); SendMessageW(controls_[toggle.id],BM_SETCHECK,toggles_.value(toggle.action)?BST_CHECKED:BST_UNCHECKED,0);
            reason(toggle.reason,trainer::feature(s,toggle.action),messageText(s,toggle.message,L"接口已就绪"),messageText(s,toggle.message,L"当前接口尚未核验"));
        }
        bool hasRule=!selectedRule().is_null();
        enable(Rules,state_.connected && allowed && !ipc_.busy() && !rules_.entries.empty());
        enable(RuleAdd,available("rules") && hasRule && trainer::ruleCapability(s,"add"));
        enable(RuleRemove,available("rules") && hasRule && trainer::ruleCapability(s,"remove") && boolMember(selectedRule(),"enabled"));
        enable(RuleCatalog,available("rules_catalog"));
        bool values=available("rule_values") && trainer::ruleCapability(s,"values") && trainer::finite(trainer::item(selectedField(),"value"));
        for(int id:{RuleFields,RuleValue,RuleValueApply}) enable(id,values);
        bool levelOK=available("level") && !levels_.entries.empty(); const auto& level=trainer::findEntry(trainer::item(s,"levels"),levels_.selected());
        if (trainer::item(level,"available").is_boolean() && !boolMember(level,"available")) levelOK=false;
        enable(Levels,available("level") && !levels_.entries.empty()); enable(LevelApply,levelOK);
        reason(CoinsReason,trainer::feature(s,"coins"),L"设定当前鬼币余额",messageText(s,"coin_message",L"鬼币读写接口尚未就绪"));
        reason(AlcoholReason,trainer::feature(s,"alcohol") && !drinks_.entries.empty(),L"选择左、中或右杯；度数为 -99 到 99 的整数",drinks_.entries.empty()?L"酒杯尚未摆上桌；等待发酒":L"当前杯调酒接口尚未核验");
        reason(CardsReason,trainer::feature(s,"cards") && !cards_.entries.empty(),L"可选择 "+std::to_wstring(cards_.entries.size())+L" 种卡牌；数量是本次新增张数",L"尚未载入可用卡牌，或当前发卡接口不可用");
        reason(HandLimitReason,trainer::feature(s,"hand_limit"),L"修改有效上限；已有手牌不会自动减少",messageText(s,"hand_limit_message",L"玩家有效手牌上限暂不可读取"));
        reason(PlayerLPReason,trainer::feature(s,"max_health"),L"只修改玩家生命 LP；女神酒精耐受见下方",L"当前未提供可修改的玩家 LP；耐受不是生命 LP");
        reason(AlcoholMaxReason,trainer::feature(s,"max_alcohol"),L"分别修改双方酒精耐受；不把耐受当作 LP",L"双方耐受接口尚未同时就绪");
        reason(RuleStatus,hasRule && trainer::feature(s,"rules"),boolMember(selectedRule(),"enabled")?L"所选规则：已生效；最多同时两条":L"所选规则：未生效；最多同时两条",L"当前没有可修改的规则对象，可尝试读取全部规则");
        label(RuleNote,messageText(s,"rule_values_note",L"数值字段必须已映射到活动规则效果；字段显示不等于修改成功。"));
        reason(LevelReason,levelOK,L"可选择目标关；切换与排队状态以游戏确认显示",messageText(s,"level_message",L"当前后端尚未开放选关能力"));
        updateGlasses(); InvalidateRect(expanded_,nullptr,FALSE);
    }
    void ackTick() {
        if(!ipc_.busy()) return;
        if(auto reply=ipc_.poll()) {
            toggles_.acknowledge(*reply); setResult(wide(reply->message),!reply->ok);
            connection_=wide(state_.message); refresh(); publishStatus();
        }
    }
    void tick() {
        state_=ipc_.state(); connection_=wide(state_.message); if(ipc_.busy() && state_.connected) connection_=L"游戏已连接 · 等待操作确认";
        refresh(); publishStatus();
    }
    void onCommand(int id,int notification) {
        if(id==Allow) { allowed=SendMessageW(allow_,BM_GETCHECK,0,0)==BST_CHECKED; setResult(allowed?L"已允许后续修改":L"已暂停后续修改；实时读数继续更新",false); refresh(); return; }
        if(id==Collapse || id==IDCANCEL) { showExpanded(false); return; }
        if(id==Quit) { quitting_=true; PostQuitMessage(0); return; }
        if(id==ToggleHidden) { toggleHide(); return; }
        if(id==ToggleExpanded) { showExpanded(hidden || !expanded); return; }
        if(id==TrayShow) { showExpanded(false); return; }
        if(notification==CBN_SELCHANGE && (id==Rules || id==RuleFields || id==Levels)) { refresh(); return; }
        if(notification!=BN_CLICKED) return;
        std::int64_t value=0;
        switch(id) {
        case CoinsApply: if(inputInteger(CoinsEdit,0,2147483647,value,L"鬼币请输入 0 到 2147483647 的整数")) submit({{"action","coins"},{"value",value}}); break;
        case AlcoholApply: if(inputInteger(AlcoholEdit,-99,99,value,L"度数请输入 -99 到 99 的整数")) submit({{"action","alcohol"},{"drink_id",drinks_.selected()},{"value",value}}); break;
        case GiveCard: if(inputInteger(CardCount,1,99,value,L"发卡数量请输入 1 到 99 的整数")) submit({{"action","give_card"},{"card_id",cards_.selected()},{"count",value}}); break;
        case HandLimitApply: if(inputInteger(HandLimitEdit,1,1000,value,L"手牌上限请输入 1 到 1000 的整数")) submit({{"action","hand_limit"},{"value",value}}); break;
        case PlayerLPApply: if(inputInteger(PlayerLPEdit,1,1000000,value,L"玩家 LP 上限请输入 1 到 1000000 的整数")) submit({{"action","max_health"},{"who","player"},{"value",value}}); break;
        case PlayerAlcoholApply: case OpponentAlcoholApply:
            if(inputInteger(id==PlayerAlcoholApply?PlayerAlcoholEdit:OpponentAlcoholEdit,1,1000000,value,L"耐受上限请输入 1 到 1000000 的整数")) {
                submit({{"action","max_alcohol"},{"who",id==PlayerAlcoholApply?"player":"opponent"},{"value",value}});
            }
            break;
        case CardMax: case CardBoost: case CardUnlock: {
            const char* action=id==CardMax?"card_max":id==CardBoost?"card_boost":"card_alcohol_unlock";
            bool enabled=SendMessageW(controls_[id],BM_GETCHECK,0,0)==BST_CHECKED;
            SendMessageW(controls_[id],BM_SETCHECK,toggles_.value(action)?BST_CHECKED:BST_UNCHECKED,0);
            submit({{"action",action},{"enabled",enabled}}); break; }
        case RuleAdd: case RuleRemove: submit({{"action","rules"},{"rule_id",rules_.selected()},{"enabled",id==RuleAdd}}); break;
        case RuleCatalog: submit({{"action","rules_catalog"}}); break;
        case RuleValueApply: {
            double n=0; if(!trainer::parseFinite(input(RuleValue),n)) { setResult(L"规则数值请输入有效数字",true); break; }
            submit({{"action","rule_value"},{"rule_id",rules_.selected()},{"field_id",fields_.selected()},{"value",n}}); break; }
        case LevelApply: submit({{"action","level"},{"level_id",levels_.selected()}}); break;
        default: break;
        }
    }
    void trayMenu() {
        HMENU menu=CreatePopupMenu(); AppendMenuW(menu,MF_STRING,TrayShow,L"显示小胶囊"); AppendMenuW(menu,MF_STRING,ToggleExpanded,L"展开 / 收起（F6）");
        AppendMenuW(menu,MF_STRING,ToggleHidden,L"隐藏 / 恢复（F5）"); AppendMenuW(menu,MF_SEPARATOR,0,nullptr); AppendMenuW(menu,MF_STRING,Quit,L"退出修改器");
        POINT point{}; GetCursorPos(&point); SetForegroundWindow(expanded_);
        int command=TrackPopupMenu(menu,TPM_RETURNCMD|TPM_RIGHTBUTTON,point.x,point.y,0,expanded_,nullptr); DestroyMenu(menu);
        if(command) onCommand(command,BN_CLICKED);
        PostMessageW(expanded_,WM_NULL,0,0);
    }
    void draw(HWND window,HDC dc) {
        int saved=SaveDC(dc); RECT rect{}; GetClientRect(window,&rect); FillRect(dc,&rect,brush_); SetBkMode(dc,TRANSPARENT);
        auto drawText=[&](const std::wstring& value,HFONT font,COLORREF color,RECT area,UINT flags=DT_LEFT|DT_NOPREFIX|DT_WORDBREAK) {
            SelectObject(dc,font); SetTextColor(dc,color); DrawTextW(dc,value.c_str(),static_cast<int>(value.size()),&area,flags);
        };
        if(window==pill_) {
            HPEN pen=CreatePen(PS_SOLID,1,RGB(136,146,154)); auto old=SelectObject(dc,pen); auto oldBrush=SelectObject(dc,GetStockObject(NULL_BRUSH));
            RoundRect(dc,0,0,rect.right,rect.bottom,S(72),S(72)); SelectObject(dc,oldBrush); SelectObject(dc,old); DeleteObject(pen);
            drawText(L"›",bold_,kText,RECT{0,S(12),rect.right,S(40)},DT_CENTER|DT_SINGLELINE);
            drawText(L"控\n制",pillFont_,kText,RECT{0,S(46),rect.right,S(98)},DT_CENTER);
            for(std::size_t n=0;n<glasses_.size();++n) drawText(glasses_[n],pillValueFont_,state_.connected?kText:kMuted,RECT{S(2),S(118+static_cast<int>(n)*27),rect.right-S(2),S(143+static_cast<int>(n)*27)},DT_CENTER|DT_SINGLELINE|DT_NOPREFIX);
        } else if(window==expanded_) {
            drawText(L"功能控制",titleFont_,kText,RECT{S(24),S(14),rect.right-S(70),S(57)});
            drawText(L"外置控制 · 拖动标题移动",small_,kTeal,RECT{S(24),S(61),rect.right-S(20),S(82)});
            drawText(connection_,bold_,state_.connected?kTeal:kMuted,RECT{S(24),S(85),rect.right-S(20),S(113)});
            drawText(result_,font_,resultError_?RGB(255,135,135):kText,RECT{S(24),rect.bottom-S(67),rect.right-S(24),rect.bottom-S(27)});
            std::wstring keys=L"F5 隐藏/恢复 · F6 展开/收起 · "+wide(kVersion);
            if(uiTest_) keys=L"隔离 UI 自测 · 未注册全局热键 · 非游戏数据";
            else if(!f5_ || !f6_) keys=L"热键注册失败，可用托盘菜单；F5错误 "+std::to_wstring(f5Error_)+L" / F6错误 "+std::to_wstring(f6Error_);
            drawText(keys,small_,kMuted,RECT{S(24),rect.bottom-S(23),rect.right-S(16),rect.bottom-S(3)});
        }
        RestoreDC(dc,saved);
    }
    void paint(HWND window) {
        PAINTSTRUCT ps{}; HDC dc=BeginPaint(window,&ps); draw(window,dc);
        EndPaint(window,&ps);
    }
    void printOwnClient(HWND window,HDC dc) {
        draw(window,dc);
        for(HWND child=GetWindow(window,GW_CHILD);child;child=GetWindow(child,GW_HWNDNEXT)) {
            if(!(GetWindowLongPtrW(child,GWL_STYLE)&WS_VISIBLE)) continue;
            RECT bounds{}; GetWindowRect(child,&bounds); MapWindowPoints(nullptr,window,reinterpret_cast<POINT*>(&bounds),2);
            int saved=SaveDC(dc); IntersectClipRect(dc,bounds.left,bounds.top,bounds.right,bounds.bottom);
            POINT origin{}; GetViewportOrgEx(dc,&origin); SetViewportOrgEx(dc,origin.x+bounds.left,origin.y+bounds.top,nullptr);
            SendMessageW(child,WM_PRINT,reinterpret_cast<WPARAM>(dc),PRF_CLIENT|PRF_NONCLIENT|PRF_CHILDREN|PRF_ERASEBKGND);
            RestoreDC(dc,saved);
        }
    }
    void hotkey(int id) {
        if(id!=kF5 && id!=kF6) return;
        auto index=static_cast<std::size_t>(id-kF5); ULONGLONG now=GetTickCount64();
        // MOD_NOREPEAT handles physical auto-repeat. This additionally ignores
        // duplicate deliveries in the same press burst, including own test messages.
        if(lastHotkey_[index] && now-lastHotkey_[index]<kHotkeyDuplicateWindowMs) { ++ignoredHotkeys_; return; }
        lastHotkey_[index]=now;
        if(id==kF5) toggleHide(); else showExpanded(hidden || !expanded);
        // First native paint can be slow. Start the duplicate guard after the
        // transition too, so painting cannot consume the burst's guard window.
        lastHotkey_[index]=GetTickCount64();
    }
    POINT pointerPoint(HWND window,LPARAM l) const {
        POINT point{GET_X_LPARAM(l),GET_Y_LPARAM(l)}; ClientToScreen(window,&point); return point;
    }
    static LRESULT CALLBACK windowProc(HWND window,UINT message,WPARAM w,LPARAM l) {
        App* app=reinterpret_cast<App*>(GetWindowLongPtrW(window,GWLP_USERDATA));
        if(message==WM_NCCREATE) { app=static_cast<App*>(reinterpret_cast<CREATESTRUCTW*>(l)->lpCreateParams); SetWindowLongPtrW(window,GWLP_USERDATA,reinterpret_cast<LONG_PTR>(app)); }
        if(app) return app->dispatch(window,message,w,l);
        return DefWindowProcW(window,message,w,l);
    }
    LRESULT dispatch(HWND window,UINT message,WPARAM w,LPARAM l) {
        switch(message) {
        case WM_PAINT: paint(window); return 0;
        case WM_PRINT: case WM_PRINTCLIENT: if(w) printOwnClient(window,reinterpret_cast<HDC>(w)); return 0;
        case WM_ERASEBKGND: return 1;
        case WM_CTLCOLORSTATIC: case WM_CTLCOLORBTN: {
            bool banner=reinterpret_cast<HWND>(l)==glassBanner_;
            SetTextColor(reinterpret_cast<HDC>(w),banner?(state_.connected?kTeal:kMuted):kText);
            SetBkColor(reinterpret_cast<HDC>(w),banner?kBannerBackground:kBackground);
            return reinterpret_cast<LRESULT>(banner?bannerBrush_:brush_);
        }
        case WM_CTLCOLOREDIT: SetTextColor(reinterpret_cast<HDC>(w),kText); SetBkColor(reinterpret_cast<HDC>(w),RGB(38,44,51)); return reinterpret_cast<LRESULT>(editBrush_);
        case WM_COMMAND: onCommand(LOWORD(w),HIWORD(w)); return 0;
        case WM_NOTIFY:
            if(reinterpret_cast<NMHDR*>(l)->hwndFrom==tabs_ && reinterpret_cast<NMHDR*>(l)->code==TCN_SELCHANGE) { changePage(); return 0; } break;
        case WM_SIZE: if(window==expanded_ && tabs_) layout(); return 0;
        case WM_TIMER: if(w==kTick) tick(); else if(w==kAckTickTimer) ackTick(); return 0;
        case WM_HOTKEY: hotkey(static_cast<int>(w)); return 0;
        case WM_CLOSE: if(!quitting_) { showExpanded(false); return 0; } break;
        case WM_NCHITTEST: {
            LRESULT hit=DefWindowProcW(window,message,w,l);
            if(window==expanded_ && hit==HTCLIENT) { POINT p{GET_X_LPARAM(l),GET_Y_LPARAM(l)}; ScreenToClient(window,&p); if(p.y<S(80)) return HTCAPTION; }
            return hit; }
        case WM_MOVE:
            if(!programmaticMove_ && ((window==pill_ && !expanded) || (window==expanded_ && expanded))) { RECT box{}; GetWindowRect(window,&box); anchor_={box.left,box.top}; } return 0;
        case WM_EXITSIZEMOVE: saveAnchor(); return 0;
        case WM_MOUSEACTIVATE: if(window==pill_) return MA_NOACTIVATE; break;
        case WM_LBUTTONDOWN:
            if(window==pill_) { dragging_=true; dragMoved_=false; dragStart_=pointerPoint(window,l); RECT r{}; GetWindowRect(window,&r); dragOrigin_={r.left,r.top}; if(!uiTest_) SetCapture(window); return 0; } break;
        case WM_MOUSEMOVE:
            if(window==pill_ && dragging_) { POINT p=pointerPoint(window,l); int dx=p.x-dragStart_.x,dy=p.y-dragStart_.y; if(std::abs(dx)>=S(4) || std::abs(dy)>=S(4)) dragMoved_=true;
                if(dragMoved_) SetWindowPos(window,HWND_TOPMOST,dragOrigin_.x+dx,dragOrigin_.y+dy,0,0,SWP_NOSIZE|SWP_NOACTIVATE);
                return 0;
            } break;
        case WM_LBUTTONUP:
            if(window==pill_ && dragging_) { dragging_=false; if(!uiTest_) ReleaseCapture(); if(!dragMoved_) showExpanded(true); else saveAnchor(); return 0; } break;
        case WM_CAPTURECHANGED: if(window==pill_) dragging_=false; return 0;
        case WM_VSCROLL: case WM_MOUSEWHEEL:
            if(message==WM_MOUSEWHEEL && window==expanded_)
                return SendMessageW(pages_[static_cast<std::size_t>(currentPage_)].window,message,w,l);
            for(auto& page:pages_) if(page.window==window) {
                int next=page.scroll;
                if(message==WM_MOUSEWHEEL) next-=GET_WHEEL_DELTA_WPARAM(w)/WHEEL_DELTA*S(72);
                else { RECT client{}; GetClientRect(window,&client); switch(LOWORD(w)) {
                    case SB_LINEUP:next-=S(28);break;case SB_LINEDOWN:next+=S(28);break;
                    case SB_PAGEUP:next-=client.bottom;break;case SB_PAGEDOWN:next+=client.bottom;break;
                    case SB_THUMBTRACK:case SB_THUMBPOSITION:{SCROLLINFO info{sizeof(info),SIF_TRACKPOS,0,0,0,0,0};GetScrollInfo(window,SB_VERT,&info);next=info.nTrackPos;break;} default:break;}}
                scroll(page,next); return 0;
            } break;
        case kTrayMessage: if(l==WM_RBUTTONUP || l==WM_CONTEXTMENU) trayMenu(); else if(l==WM_LBUTTONUP) showExpanded(hidden || !expanded); return 0;
        default: break;
        }
        return DefWindowProcW(window,message,w,l);
    }
public:
    App(HINSTANCE instance,fs::path directory,bool uiTest=false):instance_(instance),ipc_(std::move(directory),uiTest?std::chrono::milliseconds(1000):std::chrono::seconds(8)),uiTest_(uiTest) {}
    ~App() {
        if(f5_) UnregisterHotKey(expanded_,kF5);
        if(f6_) UnregisterHotKey(expanded_,kF6);
        if(expanded_) { KillTimer(expanded_,kTick); KillTimer(expanded_,kAckTickTimer); }
        if(tray_.cbSize) Shell_NotifyIconW(NIM_DELETE,&tray_);
        quitting_=true; if(pill_) DestroyWindow(pill_); if(expanded_) DestroyWindow(expanded_);
        for(HFONT font:{font_,bold_,titleFont_,pillFont_,pillValueFont_,small_}) if(font) DeleteObject(font);
        if(brush_) DeleteObject(brush_);
        if(editBrush_) DeleteObject(editBrush_);
        if(bannerBrush_) DeleteObject(bannerBrush_);
    }
    bool initialize() {
        dpi_=GetDpiForSystem();
        brush_=CreateSolidBrush(kBackground); editBrush_=CreateSolidBrush(RGB(38,44,51)); bannerBrush_=CreateSolidBrush(kBannerBackground); fonts();
        WNDCLASSEXW cls{}; cls.cbSize=sizeof(cls); cls.style=CS_DROPSHADOW; cls.lpfnWndProc=windowProc; cls.hInstance=instance_;
        cls.hCursor=LoadCursorW(nullptr,IDC_ARROW); cls.hIcon=LoadIconW(nullptr,IDI_APPLICATION); cls.hbrBackground=brush_; cls.lpszClassName=L"PukeyTrainerNative041";
        if(!RegisterClassExW(&cls) && GetLastError()!=ERROR_CLASS_ALREADY_EXISTS) return false;
        std::wstring windowTitle=L"酒鬼女神 · 功能控制 "+wide(kVersion);
        expanded_=CreateWindowExW(WS_EX_TOPMOST|WS_EX_TOOLWINDOW|WS_EX_CONTROLPARENT,cls.lpszClassName,windowTitle.c_str(),WS_POPUP|WS_CLIPCHILDREN,
            0,0,S(560),S(800),nullptr,nullptr,instance_,this);
        pill_=CreateWindowExW(WS_EX_TOPMOST|WS_EX_TOOLWINDOW|WS_EX_NOACTIVATE,cls.lpszClassName,L"酒鬼女神 · 控制胶囊",WS_POPUP,0,0,S(72),S(228),nullptr,nullptr,instance_,this);
        if(!expanded_ || !pill_) return false;
        allow_=CreateWindowExW(0,L"BUTTON",L"允许修改 · 仅控制后续操作",WS_CHILD|WS_VISIBLE|WS_TABSTOP|BS_AUTOCHECKBOX,0,0,0,0,expanded_,reinterpret_cast<HMENU>(static_cast<INT_PTR>(Allow)),instance_,nullptr);
        SetWindowTheme(allow_,L"",L"");
        SendMessageW(allow_,WM_SETFONT,reinterpret_cast<WPARAM>(font_),TRUE); SendMessageW(allow_,BM_SETCHECK,BST_CHECKED,0);
        glassBanner_=CreateWindowExW(0,L"STATIC",L"左 —    ·    中 —    ·    右 —",WS_CHILD|WS_VISIBLE|WS_BORDER|SS_CENTER|SS_CENTERIMAGE|SS_NOPREFIX,0,0,0,0,expanded_,nullptr,instance_,nullptr);
        if(!glassBanner_) return false;
        SendMessageW(glassBanner_,WM_SETFONT,reinterpret_cast<WPARAM>(bold_),TRUE);
        controls_[Collapse]=CreateWindowExW(0,L"BUTTON",L"‹",WS_CHILD|WS_VISIBLE|WS_TABSTOP|BS_PUSHBUTTON,0,0,0,0,expanded_,reinterpret_cast<HMENU>(static_cast<INT_PTR>(Collapse)),instance_,nullptr);
        SendMessageW(controls_[Collapse],WM_SETFONT,reinterpret_cast<WPARAM>(bold_),TRUE);
        tabs_=CreateWindowExW(0,WC_TABCONTROLW,L"",WS_CHILD|WS_VISIBLE|WS_TABSTOP,0,0,0,0,expanded_,nullptr,instance_,nullptr);
        SendMessageW(tabs_,WM_SETFONT,reinterpret_cast<WPARAM>(font_),TRUE);
        std::array<std::wstring,4> names{{L"调酒与卡牌",L"生命与耐受",L"女神规则",L"随时选关"}};
        for(std::size_t n=0;n<names.size();++n) { TCITEMW tab{}; tab.mask=TCIF_TEXT; tab.pszText=names[n].data(); SendMessageW(tabs_,TCM_INSERTITEMW,n,reinterpret_cast<LPARAM>(&tab));
            pages_[n].window=CreateWindowExW(WS_EX_CONTROLPARENT,cls.lpszClassName,L"",WS_CHILD|WS_CLIPCHILDREN|WS_VSCROLL,0,0,0,0,expanded_,nullptr,instance_,this); }
        buildControls(); layout(); changePage(); loadAnchor();
        if(!uiTest_) {
            f5_=RegisterHotKey(expanded_,kF5,MOD_NOREPEAT,VK_F5)!=FALSE; if(!f5_) f5Error_=GetLastError();
            f6_=RegisterHotKey(expanded_,kF6,MOD_NOREPEAT,VK_F6)!=FALSE; if(!f6_) f6Error_=GetLastError();
            tray_.cbSize=sizeof(tray_); tray_.hWnd=expanded_; tray_.uID=1; tray_.uFlags=NIF_MESSAGE|NIF_ICON|NIF_TIP; tray_.uCallbackMessage=kTrayMessage;
            tray_.hIcon=LoadIconW(nullptr,IDI_APPLICATION); std::wstring tip=L"酒鬼女神修改器 "+wide(kVersion)+L" · F5隐藏/恢复 · F6展开/收起";
            std::copy_n(tip.c_str(),std::min(tip.size()+1,std::size(tray_.szTip)),tray_.szTip); Shell_NotifyIconW(NIM_ADD,&tray_);
        }
        tick(); showExpanded(false);
        if(!uiTest_) { SetTimer(expanded_,kTick,kRefreshMilliseconds,nullptr); SetTimer(expanded_,kAckTickTimer,kAckPollMilliseconds,nullptr); }
        return true;
    }
    void showExpanded(bool value) {
        ++transitionCount_;
        hidden=false; expanded=value;
        if(value) {
            if(!uiTest_) { HWND current=GetForegroundWindow(); if(current!=expanded_ && current!=pill_) previousForeground_=current; }
            place(expanded_,560,800); ShowWindow(expanded_,uiTest_?SW_SHOWNOACTIVATE:SW_SHOW); if(!uiTest_) SetForegroundWindow(expanded_); ShowWindow(pill_,SW_HIDE);
        } else {
            bool wasForeground=GetForegroundWindow()==expanded_; place(pill_,72,228); ShowWindow(pill_,SW_SHOWNOACTIVATE); ShowWindow(expanded_,SW_HIDE); restoreFocus(wasForeground);
        }
        layout(); saveAnchor(); publishStatus();
    }
    void toggleHide() {
        if(hidden) { showExpanded(false); return; }
        ++transitionCount_;
        bool wasForeground=GetForegroundWindow()==expanded_;
        ShowWindow(pill_,SW_HIDE); ShowWindow(expanded_,SW_HIDE); hidden=true; expanded=false; restoreFocus(wasForeground); publishStatus();
    }
#include "TrainerUiSelfTest.inc"
    int run() {
        MSG message{};
        while(GetMessageW(&message,nullptr,0,0)>0) {
            processNativeMessage(message);
        }
        return static_cast<int>(message.wParam);
    }
};
} // namespace

int WINAPI wWinMain(HINSTANCE instance,HINSTANCE,PWSTR,int) {
    int argc=0; LPWSTR* argv=CommandLineToArgvW(GetCommandLineW(),&argc);
    if(!argv) return 2;
    fs::path ipc=L"C:\\codex_trainer",report; int testMode=0;
    for(int n=1;n<argc;++n) {
        std::wstring argument=argv[n];
        if((argument==L"--ipc-dir" || argument==L"--self-test" || argument==L"--ui-self-test") && n+1<argc) {
            std::wstring value=argv[++n];
            if(value.empty() || value.rfind(L"--",0)==0) { LocalFree(argv); OutputDebugStringW(L"Trainer: option needs a non-empty path, not another option.\n"); return 2; }
            if(argument==L"--ipc-dir") ipc=value;
            else {
                if(testMode) { LocalFree(argv); OutputDebugStringW(L"Trainer: choose exactly one test mode.\n"); return 2; }
                testMode=argument==L"--self-test"?1:2; report=value;
            }
        } else { LocalFree(argv); OutputDebugStringW(L"Trainer: invalid arguments; use --ipc-dir PATH, --self-test REPORT or --ui-self-test REPORT.\n"); return 2; }
    }
    if(argv) LocalFree(argv);
    if(testMode==1) return trainer::runSelfTest(report);
    if(testMode==2) {
        // Deliberately branch before the production mutex, global hotkeys,
        // tray and user configuration. The --ipc-dir argument is never used.
        fs::path temporary; int result=1;
        try {
            temporary=fs::temp_directory_path()/("pukey-trainer-ui-test-"+trainer::newId()); fs::create_directories(temporary);
            SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
            INITCOMMONCONTROLSEX controls{sizeof(controls),ICC_STANDARD_CLASSES|ICC_TAB_CLASSES};
            if(!InitCommonControlsEx(&controls)) throw std::runtime_error("InitCommonControlsEx failed");
            App app(instance,temporary,true);
            if(!app.initialize()) throw std::runtime_error("isolated App initialize failed");
            result=app.runUiSelfTest(report);
        } catch(const std::exception& failure) {
            std::string error;
            trainer::writeAtomic(report,{{"ok",false},{"native_ui_interaction_tested",false},{"game_runtime_tested",false},
                {"isolated_ipc_only",true},{"failures",Json::array({failure.what()})}},error);
        }
        if(!temporary.empty()) { std::error_code error; fs::remove_all(temporary,error); }
        return result;
    }
    // Acquire before creating any window or registering either global hotkey.
    HANDLE mutex=CreateMutexW(nullptr,FALSE,L"Local\\PukeyGoddessTrainer.SingleInstance.v1");
    if(!mutex) { MessageBoxW(nullptr,L"无法创建修改器单实例锁。",L"启动失败",MB_ICONERROR); return 1; }
    DWORD lock=WaitForSingleObject(mutex,0);
    if(lock!=WAIT_OBJECT_0 && lock!=WAIT_ABANDONED) { CloseHandle(mutex); return lock==WAIT_TIMEOUT?0:1; }
    int result=1;
    try {
        SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        INITCOMMONCONTROLSEX controls{sizeof(controls),ICC_STANDARD_CLASSES|ICC_TAB_CLASSES}; InitCommonControlsEx(&controls);
        App app(instance,ipc); if(app.initialize()) result=app.run();
        else MessageBoxW(nullptr,L"无法创建原生控制面板。",L"启动失败",MB_ICONERROR);
    } catch(const std::exception& failure) { MessageBoxW(nullptr,wide(failure.what()).c_str(),L"修改器错误",MB_ICONERROR); }
    ReleaseMutex(mutex); CloseHandle(mutex); return result;
}
