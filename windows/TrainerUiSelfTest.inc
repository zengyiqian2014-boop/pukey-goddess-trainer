    // Runs inside the production App, using its real HWNDs and dispatch path.
    // Only the backend is replaced by atomic JSON files in a new temp directory.
    int runUiSelfTest(const fs::path& reportPath) {
        Json report={{"version",kVersion},{"platform","windows"},{"ok",false},
            {"native_ui_interaction_tested",true},{"manual_desktop_acceptance",false},{"game_runtime_tested",false},
            {"game_requests_sent",0},{"isolated_ipc_only",true},{"production_mutex_acquired",false},
            {"global_hotkeys_registered",false},{"user_configuration_accessed",false},
            {"external_input_injected",false},{"third_party_windows_automated",false},
            {"screenshot_scope","Only this App's own HWNDs via PrintWindow / WM_PRINT; isolated fixture data"},
            {"hotkey_test_scope","Own WM_HOTKEY dispatch with duplicate-message guard; no physical keyboard or global registration test"}};
        Json checks=Json::object(),failures=Json::array(),images=Json::array(),roundtrips=Json::array();
        auto check=[&](bool ok,const std::string& name) { checks[name]=ok; if(!ok) failures.push_back(name); };
        auto pump=[&]() {
            MSG message{};
            while(PeekMessageW(&message,nullptr,0,0,PM_REMOVE)) {
                if(message.message==WM_QUIT) continue;
                processNativeMessage(message);
            }
            UpdateWindow(expanded_); UpdateWindow(pill_);
        };
        auto click=[&](int id) { SendMessageW(controls_.at(id),BM_CLICK,0,0); pump(); };
        auto editValue=[&](int id,const wchar_t* value) { SendMessageW(controls_.at(id),WM_SETTEXT,0,reinterpret_cast<LPARAM>(value)); };
        auto select=[&](Combo& combo,int id,const Json& value) {
            bool found=false;
            for(std::size_t n=0;n<combo.entries.size();++n) if(combo.entries[n].id==value) {
                SendMessageW(combo.window,CB_SETCURSEL,n,0);
                SendMessageW(GetParent(combo.window),WM_COMMAND,MAKEWPARAM(id,CBN_SELCHANGE),reinterpret_cast<LPARAM>(combo.window)); found=true; break;
            }
            if(!found) throw std::runtime_error("fixture choice missing: "+value.dump());
            pump();
        };
        auto tab=[&](int n) {
            SendMessageW(tabs_,TCM_SETCURSEL,static_cast<WPARAM>(n),0);
            NMHDR notice{tabs_,0,TCN_SELCHANGE};
            SendMessageW(expanded_,WM_NOTIFY,0,reinterpret_cast<LPARAM>(&notice)); pump();
        };
        auto ownTick=[&]() { SendMessageW(expanded_,WM_TIMER,kTick,0); pump(); };
        auto ownAck=[&]() { SendMessageW(expanded_,WM_TIMER,kAckTickTimer,0); pump(); };
        bool ackKeptStateSnapshot=true;
        std::string error;
        Json fixture={{"protocol",1},{"ready",true},{"features",Json::object()},
            {"coins",123},{"hand_count",2},{"hand_limit",6},{"player_max_lp",5},
            {"player_alcohol_max",99},{"opponent_alcohol_max",66},{"current_level",1},
            {"drinks",Json::array({{{"id","left"},{"name","隔离左杯"}},{{"id","center"},{"name","隔离中杯"}},{{"id","right"},{"name","隔离右杯"}}})},
            {"glasses",Json::array({{{"slot","left"},{"name","隔离左杯"},{"alcohol",12}},{{"slot","center"},{"name","隔离中杯"},{"alcohol",34},{"effective_alcohol",-5}},{{"slot","right"},{"name","隔离右杯"},{"alcohol",56}}})},
            {"cards",Json::array({{{"id","test/card-a"},{"name","隔离测试卡甲"}},{{"id","test/card-b"},{"name","隔离测试卡乙"}}})},
            {"rules",Json::array({
                {{"id","test/rule-a"},{"name","隔离活动规则"},{"enabled",true},{"fields",Json::array({{{"id","chance"},{"name","概率"},{"value",0.25},{"min",0},{"max",1},{"integer",false}},{{"id","count"},{"name","杯数"},{"value",2},{"min",1},{"max",4},{"integer",true}}})}},
                {{"id","test/rule-b"},{"name","隔离备用规则"},{"enabled",false},{"fields",Json::array()}}})},
            {"rule_capabilities",{{"add",true},{"remove",true},{"values",true}}},
            {"rule_values_note","隔离 UI 自测数据，不代表真实游戏验证。"},
            {"levels",Json::array({{{"id",1},{"name","第1关 · 隔离测试"},{"available",true}},{{"id",3},{"name","第3关 · 隔离测试"},{"available",true}},{{"id",5},{"name","无目标数据 · 隔离测试"},{"available",false}}})},
            {"card_max_enabled",false},{"card_boost_enabled",false},{"card_alcohol_unlock_enabled",false}};
        for(const auto& entry:trainer::actionFeatures()) fixture["features"][entry.second]=true;
        auto publish=[&]() {
            if(!trainer::writeAtomic(ipc_.directory()/"state.json",fixture,error)) throw std::runtime_error(error);
            ownTick();
        };
        auto screenshot=[&](HWND window,const std::string& name) {
            fs::path absolute=fs::absolute(reportPath); fs::path folder=absolute.parent_path()/(absolute.stem().wstring()+L"-images");
            fs::create_directories(folder); fs::path path=folder/(name+".png"); pump();
            std::string imageError; bool saved=saveOwnWindowPng(window,path,imageError);
            RECT dimensions{}; GetClientRect(window,&dimensions);
            images.push_back({{"name",name},{"path",utf8(path.wstring())},{"width",dimensions.right},{"height",dimensions.bottom},{"saved",saved},{"error",imageError}});
            check(saved,"own_hwnd_png_"+name);
        };
        auto applyFixture=[&](const Json& request) {
            auto action=trainer::text(request,"action"); const auto& value=trainer::item(request,"value");
            if(action=="coins") fixture["coins"]=value;
            else if(action=="hand_limit") fixture["hand_limit"]=value;
            else if(action=="max_health") fixture["player_max_lp"]=value;
            else if(action=="max_alcohol") fixture[trainer::text(request,"who")=="player"?"player_alcohol_max":"opponent_alcohol_max"]=value;
            else if(action=="give_card") fixture["hand_count"]=fixture["hand_count"].get<int>()+request["count"].get<int>();
            else if(action=="alcohol") { for(auto& glass:fixture["glasses"]) if(glass["slot"]==request["drink_id"]) { glass["alcohol"]=value; glass["effective_alcohol"]=value; } }
            else if(action=="card_max" || action=="card_boost" || action=="card_alcohol_unlock") fixture[action+"_enabled"]=request["enabled"];
            else if(action=="rules") { for(auto& rule:fixture["rules"]) if(rule["id"]==request["rule_id"]) rule["enabled"]=request["enabled"]; }
            else if(action=="rule_value") { for(auto& rule:fixture["rules"]) if(rule["id"]==request["rule_id"]) for(auto& field:rule["fields"]) if(field["id"]==request["field_id"]) field["value"]=value; }
        };
        auto acknowledge=[&](const Json& request,bool ok,const std::string& message,bool update=true) {
            if(ok && update) applyFixture(request);
            if(!trainer::writeAtomic(ipc_.directory()/"state.json",fixture,error) ||
               !trainer::writeAtomic(ipc_.directory()/"response.json",{{"id",request["id"]},{"ok",ok},{"message",message}},error)) throw std::runtime_error(error);
            Json priorState=state_.data; ownAck();
            ackKeptStateSnapshot=ackKeptStateSnapshot && state_.data==priorState;
            ownTick();
        };
        auto submitClick=[&](int id,const Json& expected,const std::string& name) -> Json {
            auto before=trainer::readJson(ipc_.directory()/"request.json"); click(id);
            auto request=trainer::readJson(ipc_.directory()/"request.json");
            bool matches=ipc_.busy() && request && trainer::item(*request,"protocol")==1 && trainer::item(*request,"id").is_string();
            if(request && before && trainer::item(*request,"id")==trainer::item(*before,"id")) matches=false;
            for(auto i=expected.begin();i!=expected.end();++i) if(!request || trainer::item(*request,i.key())!=i.value()) matches=false;
            check(matches,name+"_native_control_request_json");
            check(ipc_.busy() && !resultError_ && result_.find(L"等待游戏确认")!=std::wstring::npos,name+"_pending_not_success");
            if(!matches || !request) throw std::runtime_error(name+": own control failed to submit expected JSON");
            return *request;
        };
        auto roundtrip=[&](int id,const Json& expected,const std::string& name) {
            Json request=submitClick(id,expected,name); acknowledge(request,true,"隔离后端确认："+name);
            check(!ipc_.busy() && !resultError_ && result_==wide("隔离后端确认："+name),name+"_matching_ack_displayed");
            roundtrips.push_back({{"test",name},{"request",request},{"ack_ok",true}});
        };
        auto rejectedClick=[&](int id,const std::string& name) {
            auto before=trainer::readJson(ipc_.directory()/"request.json"); click(id);
            check(!ipc_.busy() && trainer::readJson(ipc_.directory()/"request.json")==before,name);
        };
        try {
            check(uiTest_ && !f5_ && !f6_ && tray_.cbSize==0,"isolation_no_global_hotkeys_or_tray");
            check(!state_.connected && !IsWindowEnabled(controls_[CoinsApply]),"initial_missing_state_gated");
            check(windowText(glassBanner_)==L"左 —    ·    中 —    ·    右 —","expanded_banner_empty_without_state");
            check(!expanded && !hidden && IsWindowVisible(pill_) && !IsWindowVisible(expanded_),"initial_nonactivating_capsule");
            check((GetWindowLongPtrW(pill_,GWL_EXSTYLE)&WS_EX_NOACTIVATE)!=0 &&
                SendMessageW(pill_,WM_MOUSEACTIVATE,0,0)==MA_NOACTIVATE,"capsule_nonactivating_style");
            auto transitions=transitionCount_; auto ignored=ignoredHotkeys_;
            for(int n=0;n<9;++n) SendMessageW(expanded_,WM_HOTKEY,kF6,MAKELPARAM(MOD_NOREPEAT,VK_F6));
            check(expanded && !hidden && IsWindowVisible(expanded_) && !IsWindowVisible(pill_) && transitionCount_==transitions+1 && ignoredHotkeys_==ignored+8,"f6_duplicate_burst_expands_once");
            Sleep(static_cast<DWORD>(kHotkeyDuplicateWindowMs+20)); SendMessageW(expanded_,WM_HOTKEY,kF6,0);
            check(!expanded && IsWindowVisible(pill_),"f6_later_tap_collapses");
            transitions=transitionCount_; ignored=ignoredHotkeys_;
            for(int n=0;n<9;++n) SendMessageW(expanded_,WM_HOTKEY,kF5,MAKELPARAM(MOD_NOREPEAT,VK_F5));
            check(hidden && !expanded && !IsWindowVisible(pill_) && !IsWindowVisible(expanded_) && transitionCount_==transitions+1 && ignoredHotkeys_==ignored+8,"f5_duplicate_burst_hides_once");
            Sleep(static_cast<DWORD>(kHotkeyDuplicateWindowMs+20)); SendMessageW(expanded_,WM_HOTKEY,kF5,0);
            check(!hidden && !expanded && IsWindowVisible(pill_) && !IsWindowVisible(expanded_),"f5_restore_capsule_only");
            Sleep(static_cast<DWORD>(kHotkeyDuplicateWindowMs+20)); SendMessageW(expanded_,WM_HOTKEY,kF5,0);
            SendMessageW(expanded_,WM_HOTKEY,kF6,0); check(!hidden && expanded,"f6_from_hidden_expands");
            click(Collapse); transitions=transitionCount_;
            RECT oldPill{}; GetWindowRect(pill_,&oldPill);
            SendMessageW(pill_,WM_LBUTTONDOWN,MK_LBUTTON,MAKELPARAM(S(10),S(20)));
            SendMessageW(pill_,WM_MOUSEMOVE,MK_LBUTTON,MAKELPARAM(S(30),S(35)));
            SendMessageW(pill_,WM_LBUTTONUP,0,MAKELPARAM(S(30),S(35)));
            RECT movedPill{}; GetWindowRect(pill_,&movedPill);
            check(!expanded && transitionCount_==transitions && (oldPill.left!=movedPill.left || oldPill.top!=movedPill.top),"capsule_drag_moves_without_expanding");
            SendMessageW(pill_,WM_LBUTTONDOWN,MK_LBUTTON,MAKELPARAM(S(10),S(20)));
            SendMessageW(pill_,WM_LBUTTONUP,0,MAKELPARAM(S(10),S(20)));
            SendMessageW(pill_,WM_LBUTTONUP,0,MAKELPARAM(S(10),S(20)));
            check(expanded && transitionCount_==transitions+1,"capsule_mouseup_click_expands_exactly_once");
            click(Collapse); SendMessageW(expanded_,WM_ACTIVATEAPP,TRUE,0); SendMessageW(expanded_,WM_ACTIVATE,WA_ACTIVE,0);
            check(!expanded && IsWindowVisible(pill_),"activation_does_not_autoexpand");
            publish(); check(state_.connected && IsWindowEnabled(controls_[CoinsApply]),"fresh_fixture_enables_real_controls");
            check(glasses_[0]==L"左 12°" && glasses_[1]==L"中 -5°" && glasses_[2]==L"右 56°","capsule_effective_signed_readings");
            check(windowText(glassBanner_)==L"左 12°    ·    中 -5°    ·    右 56°","expanded_banner_effective_signed_readings");
            screenshot(pill_,"capsule-live");
            showExpanded(true);
            check(GetParent(glassBanner_)==expanded_ && IsWindowVisible(glassBanner_),"expanded_banner_is_visible_child_of_expanded_panel");
            screenshot(expanded_,"expanded-banner-live");
            SendMessageW(expanded_,WM_COMMAND,MAKEWPARAM(ToggleHidden,BN_CLICKED),0);
            check(hidden && !IsWindowVisible(glassBanner_) && !IsWindowVisible(expanded_) && !IsWindowVisible(pill_),"expanded_banner_hides_with_panel_hide_action");
            SendMessageW(expanded_,WM_COMMAND,MAKEWPARAM(ToggleHidden,BN_CLICKED),0);
            check(!hidden && !expanded && IsWindowVisible(pill_) && !IsWindowVisible(glassBanner_),"expanded_banner_stays_hidden_on_capsule_restore");
            fixture["glasses"][0]["effective_alcohol"]=-99; publish();
            check(windowText(glassBanner_).find(L"左 -99°")!=std::wstring::npos,"expanded_banner_negative_reading_updates");
            HDC measure=GetDC(pill_); HGDIOBJ previousFont=SelectObject(measure,pillValueFont_); SIZE extent{};
            GetTextExtentPoint32W(measure,glasses_[0].c_str(),static_cast<int>(glasses_[0].size()),&extent); SelectObject(measure,previousFont); ReleaseDC(pill_,measure);
            RECT pillBox{}; GetClientRect(pill_,&pillBox); check(extent.cx<=pillBox.right-S(4),"capsule_minus99_text_fits");
            fixture["glasses"]=Json::array({{{"slot","left"},{"alcohol",12}}}); publish();
            check(glasses_[1]==L"中 —" && glasses_[2]==L"右 —","missing_cups_display_dashes"); screenshot(pill_,"capsule-missing");
            check(windowText(glassBanner_)==L"左 12°    ·    中 —    ·    右 —","expanded_banner_missing_cups_clear_old_values");
            fixture["glasses"]=Json::array({{{"slot","left"},{"alcohol",12}},{{"slot","center"},{"alcohol",34},{"effective_alcohol",-5}},{{"slot","right"},{"alcohol",56}}}); publish();
            showExpanded(true); tab(0);
            fixture["glasses"][1]["effective_alcohol"]=-7; publish();
            check(IsWindowVisible(glassBanner_) && windowText(glassBanner_)==L"左 12°    ·    中 -7°    ·    右 56°","expanded_banner_updates_while_open");
            fixture["glasses"][1]["effective_alcohol"]=-5; publish();
            SetFocus(controls_[CoinsEdit]); MSG tabKey{}; tabKey.hwnd=controls_[CoinsEdit]; tabKey.message=WM_KEYDOWN; tabKey.wParam=VK_TAB;
            HWND expectedNext=GetNextDlgTabItem(expanded_,controls_[CoinsEdit],FALSE); processNativeMessage(tabKey);
            check(expectedNext==controls_[CoinsApply] && GetFocus()==expectedNext,"own_native_tab_key_moves_focus");
            editValue(CoinsEdit,L"999"); roundtrip(CoinsApply,{{"action","coins"},{"value",999}},"coins");
            select(drinks_,Drinks,"center"); editValue(AlcoholEdit,L"-5");
            Json rejected=submitClick(AlcoholApply,{{"action","alcohol"},{"drink_id","center"},{"value",-5}},"center_minus5");
            trainer::writeAtomic(ipc_.directory()/"response.json",{{"id","unrelated-id"},{"ok",true},{"message","wrong ACK"}},error); ownAck();
            check(ipc_.busy() && result_.find(L"等待游戏确认")!=std::wstring::npos,"wrong_ack_keeps_ui_pending");
            SendMessageW(pages_[0].window,WM_COMMAND,MAKEWPARAM(CoinsApply,BN_CLICKED),reinterpret_cast<LPARAM>(controls_[CoinsApply]));
            check(trainer::readJson(ipc_.directory()/"request.json")==std::optional<Json>(rejected),"one_ui_request_in_flight");
            acknowledge(rejected,false,"隔离后端明确拒绝");
            check(!ipc_.busy() && resultError_ && result_==L"隔离后端明确拒绝","backend_failure_displayed_not_success");
            for(const wchar_t* invalid:{L"-100",L"100",L"1.5"}) { editValue(AlcoholEdit,invalid); rejectedClick(AlcoholApply,"invalid_alcohol_"+utf8(invalid)); }
            editValue(AlcoholEdit,L"-99"); roundtrip(AlcoholApply,{{"action","alcohol"},{"drink_id","center"},{"value",-99}},"alcohol_min");
            editValue(AlcoholEdit,L"99"); roundtrip(AlcoholApply,{{"action","alcohol"},{"drink_id","center"},{"value",99}},"alcohol_max");
            editValue(AlcoholEdit,L"-5"); roundtrip(AlcoholApply,{{"action","alcohol"},{"drink_id","center"},{"value",-5}},"alcohol_center");
            select(cards_,Cards,"test/card-b"); editValue(CardCount,L"2"); roundtrip(GiveCard,{{"action","give_card"},{"card_id","test/card-b"},{"count",2}},"give_card");
            for(auto toggle:std::array<std::pair<int,const char*>,3>{{{CardMax,"card_max"},{CardBoost,"card_boost"},{CardUnlock,"card_alcohol_unlock"}}}) {
                Json request=submitClick(toggle.first,{{"action",toggle.second},{"enabled",true}},toggle.second);
                check(SendMessageW(controls_[toggle.first],BM_GETCHECK,0,0)==BST_UNCHECKED,std::string(toggle.second)+"_no_optimistic_check");
                acknowledge(request,false,"隔离开关拒绝");
                check(resultError_ && SendMessageW(controls_[toggle.first],BM_GETCHECK,0,0)==BST_UNCHECKED,std::string(toggle.second)+"_failure_rolls_back");
                roundtrip(toggle.first,{{"action",toggle.second},{"enabled",true}},std::string(toggle.second)+"_enable");
                check(SendMessageW(controls_[toggle.first],BM_GETCHECK,0,0)==BST_CHECKED,std::string(toggle.second)+"_confirmed_check");
                fixture[std::string(toggle.second)+"_enabled"]=false; publish();
                check(SendMessageW(controls_[toggle.first],BM_GETCHECK,0,0)==BST_UNCHECKED,std::string(toggle.second)+"_backend_state_correction");
            }
            editValue(HandLimitEdit,L"1000"); roundtrip(HandLimitApply,{{"action","hand_limit"},{"value",1000}},"hand_limit");
            tab(1); editValue(PlayerLPEdit,L"8"); roundtrip(PlayerLPApply,{{"action","max_health"},{"who","player"},{"value",8}},"player_lp");
            editValue(PlayerAlcoholEdit,L"120"); roundtrip(PlayerAlcoholApply,{{"action","max_alcohol"},{"who","player"},{"value",120}},"player_tolerance");
            editValue(OpponentAlcoholEdit,L"66"); roundtrip(OpponentAlcoholApply,{{"action","max_alcohol"},{"who","opponent"},{"value",66}},"opponent_tolerance");
            tab(2); select(rules_,Rules,"test/rule-b"); roundtrip(RuleAdd,{{"action","rules"},{"rule_id","test/rule-b"},{"enabled",true}},"rule_add");
            roundtrip(RuleRemove,{{"action","rules"},{"rule_id","test/rule-b"},{"enabled",false}},"rule_remove");
            select(rules_,Rules,"test/rule-a"); select(fields_,RuleFields,"count");
            Json keepRule=rules_.selected(),keepField=fields_.selected(); roundtrip(RuleCatalog,{{"action","rules_catalog"}},"rules_catalog");
            check(rules_.selected()==keepRule && fields_.selected()==keepField,"catalog_preserves_rule_and_field_selection");
            select(fields_,RuleFields,"chance"); editValue(RuleValue,L"0.75");
            roundtrip(RuleValueApply,{{"action","rule_value"},{"rule_id","test/rule-a"},{"field_id","chance"},{"value",0.75}},"rule_value");
            editValue(RuleValue,L"2"); rejectedClick(RuleValueApply,"rule_dynamic_range_rejected");
            select(fields_,RuleFields,"count"); editValue(RuleValue,L"1.5"); rejectedClick(RuleValueApply,"rule_integer_field_rejected");
            fixture["rule_capabilities"]["remove"]=false; fixture["rule_capabilities"]["values"]=false; publish();
            check(!IsWindowEnabled(controls_[RuleRemove]) && !IsWindowEnabled(controls_[RuleValueApply]),"rule_fine_capabilities_disable_controls");
            fixture["rule_capabilities"]["remove"]=true; fixture["rule_capabilities"]["values"]=true; publish();
            tab(3); select(levels_,Levels,5); check(!IsWindowEnabled(controls_[LevelApply]),"missing_level_target_disabled");
            select(levels_,Levels,3); Json levelRequest=submitClick(LevelApply,{{"action","level"},{"level_id",3}},"level");
            acknowledge(levelRequest,true,"已排队；等待切场完成",false);
            check(!resultError_ && result_==L"已排队；等待切场完成" && state_.data["current_level"]==1,"level_queue_ack_not_fake_current_level");
            fixture["current_level"]=3; publish(); check(state_.data["current_level"]==3,"level_later_snapshot_updates");
            // Every backend capability must gate the corresponding actual HWND.
            const std::array<std::pair<const char*,int>,13> gates{{{"coins",CoinsApply},{"alcohol",AlcoholApply},{"cards",GiveCard},{"hand_limit",HandLimitApply},{"max_health",PlayerLPApply},{"max_alcohol",OpponentAlcoholApply},{"card_max",CardMax},{"card_boost",CardBoost},{"card_alcohol_unlock",CardUnlock},{"rules",RuleAdd},{"rules_catalog",RuleCatalog},{"rule_values",RuleValueApply},{"level",LevelApply}}};
            for(const auto& entry:gates) {
                fixture["features"][entry.first]=false; publish(); check(!IsWindowEnabled(controls_[entry.second]),std::string("feature_false_disables_")+entry.first);
                auto before=trainer::readJson(ipc_.directory()/"request.json");
                SendMessageW(GetParent(controls_[entry.second]),WM_COMMAND,MAKEWPARAM(entry.second,BN_CLICKED),reinterpret_cast<LPARAM>(controls_[entry.second]));
                check(!ipc_.busy() && trainer::readJson(ipc_.directory()/"request.json")==before,std::string("feature_false_blocks_dispatch_")+entry.first);
                fixture["features"][entry.first]=true; publish();
            }
            SendMessageW(allow_,BM_CLICK,0,0); check(!allowed && !IsWindowEnabled(controls_[CoinsApply]),"allow_modify_off_gates_controls");
            fixture["glasses"][1]["effective_alcohol"]=-8; publish();
            check(!allowed && windowText(glassBanner_).find(L"中 -8°")!=std::wstring::npos,"expanded_banner_updates_while_modifications_paused");
            fixture["glasses"][1]["effective_alcohol"]=-5; publish();
            auto beforePaused=trainer::readJson(ipc_.directory()/"request.json");
            SendMessageW(pages_[0].window,WM_COMMAND,MAKEWPARAM(CoinsApply,BN_CLICKED),reinterpret_cast<LPARAM>(controls_[CoinsApply]));
            check(!ipc_.busy() && trainer::readJson(ipc_.directory()/"request.json")==beforePaused,"allow_modify_off_blocks_dispatch");
            SendMessageW(allow_,BM_CLICK,0,0); check(allowed && IsWindowEnabled(controls_[CoinsApply]),"allow_modify_on_restores_controls");
            // Native tab order includes all enabled input/actions; each page's
            // scroll messages must make its lowest action reachable on screen.
            std::array<int,4> bottoms{{HandLimitApply,OpponentAlcoholApply,RuleValueApply,LevelApply}};
            bool allTabs=true,allScroll=true,allBannersFixed=true;
            RECT fixedBanner{}; GetWindowRect(glassBanner_,&fixedBanner);
            for(int n=0;n<4;++n) {
                tab(n); check(currentPage_==n && IsWindowVisible(pages_[static_cast<std::size_t>(n)].window),"native_tab_page_"+std::to_string(n));
                std::vector<HWND> seen; HWND current=nullptr;
                for(int step=0;step<200;++step) {
                    current=GetNextDlgTabItem(expanded_,current,FALSE);
                    if(!current || std::find(seen.begin(),seen.end(),current)!=seen.end()) break;
                    seen.push_back(current);
                }
                for(const auto& entry:pages_[static_cast<std::size_t>(n)].controls)
                    if((GetWindowLongPtrW(entry.window,GWL_STYLE)&WS_TABSTOP) && IsWindowEnabled(entry.window))
                        allTabs=allTabs && std::find(seen.begin(),seen.end(),entry.window)!=seen.end();
                for(int step=0;step<5;++step) SendMessageW(pages_[static_cast<std::size_t>(n)].window,WM_VSCROLL,SB_PAGEDOWN,0);
                RECT buttonRect{},pageRect{}; GetWindowRect(controls_[bottoms[static_cast<std::size_t>(n)]],&buttonRect); GetWindowRect(pages_[static_cast<std::size_t>(n)].window,&pageRect);
                allScroll=allScroll && buttonRect.top>=pageRect.top && buttonRect.bottom<=pageRect.bottom;
                RECT bannerRect{},tabsRect{},allowRect{}; GetWindowRect(glassBanner_,&bannerRect); GetWindowRect(tabs_,&tabsRect); GetWindowRect(allow_,&allowRect);
                allBannersFixed=allBannersFixed && IsWindowVisible(glassBanner_) && GetParent(glassBanner_)==expanded_ &&
                    EqualRect(&fixedBanner,&bannerRect) && allowRect.bottom<=bannerRect.top && bannerRect.bottom<=tabsRect.top && tabsRect.bottom<=pageRect.top;
                if(n==0) screenshot(expanded_,"expanded-cards-bottom");
                for(int step=0;step<5;++step) SendMessageW(pages_[static_cast<std::size_t>(n)].window,WM_VSCROLL,SB_PAGEUP,0);
                screenshot(expanded_,"expanded-page-"+std::to_string(n));
            }
            check(allTabs,"all_enabled_controls_in_native_tab_order"); check(allScroll,"all_pages_bottom_actions_scroll_reachable");
            check(allBannersFixed,"expanded_banner_stays_below_allow_above_tabs_during_page_scroll");
            tab(0); scroll(pages_[0],0); SetFocus(controls_[HandLimitEdit]);
            tabKey.hwnd=controls_[HandLimitEdit]; processNativeMessage(tabKey);
            RECT focused{},viewport{}; GetWindowRect(controls_[HandLimitApply],&focused); GetWindowRect(pages_[0].window,&viewport);
            check(GetFocus()==controls_[HandLimitApply] && focused.top>=viewport.top && focused.bottom<=viewport.bottom,"native_tab_scrolls_focused_bottom_action_into_view");
            SetFocus(nullptr);
            RECT normalFrame{}; GetWindowRect(expanded_,&normalFrame);
            SetWindowPos(expanded_,nullptr,0,0,normalFrame.right-normalFrame.left,S(360),SWP_NOMOVE|SWP_NOZORDER|SWP_NOACTIVATE);
            RECT shortClient{}; GetClientRect(expanded_,&shortClient); POINT footerTop{0,shortClient.bottom-S(67)}; ClientToScreen(expanded_,&footerTop);
            bool shortPagesClearFooter=true;
            for(const auto& page:pages_) { RECT bounds{}; GetWindowRect(page.window,&bounds); shortPagesClearFooter=shortPagesClearFooter && bounds.bottom<=footerTop.y; }
            check(shortPagesClearFooter,"short_high_dpi_viewport_keeps_pages_above_footer");
            SetWindowPos(expanded_,nullptr,0,0,normalFrame.right-normalFrame.left,normalFrame.bottom-normalFrame.top,SWP_NOMOVE|SWP_NOZORDER|SWP_NOACTIVATE);
            tab(0); editValue(CoinsEdit,L"7"); Json timeout=submitClick(CoinsApply,{{"action","coins"},{"value",7}},"timeout");
            Sleep(1100); ownAck(); check(!ipc_.busy() && resultError_ && result_.find(L"结果未知")!=std::wstring::npos,"ui_timeout_unknown_not_success");
            trainer::writeAtomic(ipc_.directory()/"response.json",{{"id",timeout["id"]},{"ok",true},{"message","late ACK must not overwrite unknown"}},error); ownAck();
            check(resultError_ && result_.find(L"结果未知")!=std::wstring::npos,"late_ack_does_not_overwrite_timeout");
            fs::last_write_time(ipc_.directory()/"state.json",fs::file_time_type::clock::now()-std::chrono::seconds(11)); ownTick();
            check(!state_.connected && !IsWindowEnabled(controls_[CoinsApply]) && glasses_[0]==L"左 —" && glasses_[1]==L"中 —" && glasses_[2]==L"右 —","stale_state_clears_capsule_and_disables_controls");
            check(windowText(glassBanner_)==L"左 —    ·    中 —    ·    右 —","stale_state_clears_expanded_banner");
            showExpanded(false); screenshot(pill_,"capsule-stale"); showExpanded(true); screenshot(expanded_,"expanded-offline");
            check(previousForeground_==nullptr,"test_does_not_capture_or_restore_other_app_focus");
            check(ackKeptStateSnapshot,"ack_timer_does_not_reread_state_snapshot");
            report["state_refresh_ms"]=kRefreshMilliseconds; report["ack_poll_ms"]=kAckPollMilliseconds;
            report["capsule_logical_size"]={{"width",72},{"height",228}}; report["dpi"]=dpi_;
        } catch(const std::exception& failure) { failures.push_back(failure.what()); }
        report["checks"]=checks; report["failures"]=failures; report["images"]=images; report["json_roundtrips"]=roundtrips;
        report["ok"]=failures.empty(); report["check_count"]=checks.size();
        bool saved=trainer::writeAtomic(reportPath,report,error);
        return saved && failures.empty()?0:1;
    }
