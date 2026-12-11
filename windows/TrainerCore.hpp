#pragma once
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifdef _WIN32
#include <windows.h>
#endif
#include "vendor/nlohmann/json.hpp"
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <limits>
#include <map>
#include <optional>
#include <random>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

namespace trainer {
using Json = nlohmann::json;
namespace fs = std::filesystem;
using Clock = std::chrono::steady_clock;

inline const Json& item(const Json& object, const std::string& key) {
    static const Json missing;
    if (!object.is_object()) return missing;
    auto found = object.find(key);
    return found == object.end() ? missing : *found;
}
inline bool yes(const Json& value) { return value.is_boolean() && value.get<bool>(); }
inline std::string text(const Json& value, const std::string& fallback = {}) {
    return value.is_string() ? value.get<std::string>() : fallback;
}
inline std::string text(const Json& object, const char* key, const std::string& fallback = {}) {
    return text(item(object, key), fallback);
}
inline bool finite(const Json& value) {
    return value.is_number() && std::isfinite(value.get<double>());
}
inline bool integer(const Json& value, std::int64_t low, std::int64_t high) {
    if (!value.is_number_integer()) return false;
    if (value.is_number_unsigned() && value.get<std::uint64_t>() > static_cast<std::uint64_t>(std::numeric_limits<std::int64_t>::max())) return false;
    auto number = value.get<std::int64_t>();
    return number >= low && number <= high;
}
inline bool identifier(const Json& value, std::size_t limit) {
    if (!value.is_string()) return false;
    auto name = value.get<std::string>();
    if (name.empty() || name.size() > limit) return false;
    for (unsigned char c : name)
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
              c == '_' || c == '.' || c == '/' || c == ':' || c == '%' || c == '-')) return false;
    return true;
}
inline std::string newId() {
    static std::atomic<std::uint64_t> sequence{0};
    static const std::uint64_t salt = [] {
        try { return (static_cast<std::uint64_t>(std::random_device{}()) << 32) ^ std::random_device{}(); }
        catch (...) { return std::uint64_t{0x51a8f4b3}; }
    }();
    std::ostringstream out;
    out << "win-" << std::hex << std::chrono::system_clock::now().time_since_epoch().count() << '-' << salt << '-' << ++sequence;
    return out.str();
}
inline bool parseInteger(const std::string& input, std::int64_t low, std::int64_t high, std::int64_t& value) {
    auto first = input.find_first_not_of(" \t\r\n");
    if (first == std::string::npos) return false;
    auto last = input.find_last_not_of(" \t\r\n");
    std::string s = input.substr(first, last - first + 1);
    std::size_t at = (s[0] == '-' || s[0] == '+') ? 1 : 0;
    if (at == s.size()) return false;
    for (std::size_t i = at; i < s.size(); ++i) if (s[i] < '0' || s[i] > '9') return false;
    try { std::size_t used = 0; value = std::stoll(s, &used); return used == s.size() && value >= low && value <= high; }
    catch (...) { return false; }
}
inline bool parseFinite(const std::string& s, double& value) {
    std::istringstream in(s);
    in.imbue(std::locale::classic());
    in >> value;
    if (!in || !std::isfinite(value)) return false;
    in >> std::ws;
    return in.eof();
}
inline std::string numberText(const Json& value, const std::string& fallback = "—") {
    if (!finite(value)) return fallback;
    if (value.is_number_integer()) return value.dump();
    std::ostringstream out; out.imbue(std::locale::classic()); out << std::setprecision(12) << value.get<double>(); return out.str();
}
inline std::string degrees(const Json& value) {
    if (!finite(value)) return "—";
    std::ostringstream out; out.imbue(std::locale::classic()); out << std::fixed << std::setprecision(2) << value.get<double>();
    auto s = out.str(); while (!s.empty() && s.back() == '0') s.pop_back(); if (!s.empty() && s.back() == '.') s.pop_back();
    return s + "°";
}
inline bool feature(const Json& state, const std::string& name) { return yes(item(item(state, "features"), name)); }
inline bool ruleCapability(const Json& state, const std::string& name) { return yes(item(item(state, "rule_capabilities"), name)); }
inline const Json& findEntry(const Json& entries, const Json& id) {
    static const Json missing;
    if (!entries.is_array()) return missing;
    for (const auto& entry : entries) if (entry.is_object() && item(entry, "id") == id) return entry;
    return missing;
}
inline std::map<std::string, std::string> actionFeatures() {
    return {{"coins","coins"},{"alcohol","alcohol"},{"give_card","cards"},{"hand_limit","hand_limit"},
        {"max_health","max_health"},{"max_alcohol","max_alcohol"},{"card_max","card_max"},{"card_boost","card_boost"},
        {"card_alcohol_unlock","card_alcohol_unlock"},{"rules","rules"},{"rule_value","rule_values"},
        {"rules_catalog","rules_catalog"},{"level","level"}};
}
inline bool validateRequest(const Json& source, const Json& state, Json& clean, std::string& error) {
    const auto action = text(source, "action");
    const auto actions = actionFeatures();
    auto match = actions.find(action);
    if (match == actions.end()) { error = "不支持的操作"; return false; }
    if (!feature(state, match->second)) { error = "当前场景未提供此功能，请查看状态说明"; return false; }
    clean = {{"action", action}};
    auto value = item(source, "value");
    auto fail = [&](const std::string& message) { error = message; return false; };
    if (action == "coins" || action == "hand_limit" || action == "max_health" || action == "max_alcohol") {
        auto low = action == "coins" ? 0 : 1;
        auto high = action == "coins" ? 2147483647 : action == "hand_limit" ? 1000 : 1000000;
        if (!integer(value, low, high)) return fail("请输入范围内的整数");
        clean["value"] = value;
        if (action == "max_health" || action == "max_alcohol") {
            auto who = text(source, "who");
            if (who != "player" && (who != "opponent" || action == "max_health")) return fail("生命 LP 仅支持玩家；耐受可选择双方");
            clean["who"] = who;
            const auto& targets = item(state, "max_health_targets");
            if (action == "max_health" && targets.is_object() && item(targets, "player").is_boolean() && !yes(item(targets, "player")))
                return fail("当前未提供可修改的玩家生命 LP");
        }
    } else if (action == "alcohol") {
        auto id = item(source, "drink_id");
        if (!integer(value, -99, 99)) return fail("度数必须是 -99 到 99 的整数");
        auto name = text(id);
        if ((name != "left" && name != "center" && name != "right") || findEntry(item(state, "drinks"), id).is_null())
            return fail("请重新选择当前左杯、中杯或右杯");
        clean["drink_id"] = id; clean["value"] = value;
    } else if (action == "give_card") {
        auto id = item(source, "card_id");
        if (!identifier(id,192) || findEntry(item(state,"cards"),id).is_null()) return fail("所选卡牌不在当前游戏提供的列表中");
        if (!integer(item(source,"count"),1,99)) return fail("发卡数量必须是 1 到 99 的整数");
        clean["card_id"] = id; clean["count"] = source["count"];
    } else if (action == "card_max" || action == "card_boost" || action == "card_alcohol_unlock") {
        if (!item(source,"enabled").is_boolean()) return fail("开关必须是布尔值");
        clean["enabled"] = source["enabled"];
    } else if (action == "rules" || action == "rule_value") {
        auto id = item(source,"rule_id");
        const auto& rule = findEntry(item(state,"rules"),id);
        if (!identifier(id,256) || rule.is_null()) return fail("请重新选择当前规则列表中的规则");
        clean["rule_id"] = id;
        if (action == "rules") {
            const auto& enabled = item(source,"enabled");
            if (!enabled.is_boolean() || !ruleCapability(state,enabled.get<bool>() ? "add" : "remove")) return fail("当前未提供所选规则开关操作");
            clean["enabled"] = enabled;
        } else {
            const auto& fieldID = item(source,"field_id");
            const auto& field = findEntry(item(rule,"fields"),fieldID);
            if (!ruleCapability(state,"values") || !identifier(fieldID,256) || field.is_null()) return fail("所选规则字段尚未核验");
            if (!finite(value) || value.get<double>() < -1e9 || value.get<double>() > 1e9) return fail("规则数值超出有效范围");
            double n = value.get<double>();
            if ((yes(item(field,"integer")) && std::trunc(n) != n) ||
                (finite(item(field,"min")) && n < field["min"].get<double>()) ||
                (finite(item(field,"max")) && n > field["max"].get<double>())) return fail("规则数值不符合当前字段范围或整数要求");
            clean["field_id"] = fieldID; clean["value"] = value;
        }
    } else if (action == "level") {
        const auto& id = item(source,"level_id");
        const auto& level = findEntry(item(state,"levels"),id);
        if (!integer(id,INT32_MIN,INT32_MAX) || level.is_null() || (item(level,"available").is_boolean() && !yes(item(level,"available"))))
            return fail("所选关卡当前不可用，请刷新游戏状态");
        clean["level_id"] = id;
    }
    return true;
}

inline std::optional<Json> readJson(const fs::path& path, std::size_t limit = 262144) {
    std::error_code error;
    auto size = fs::file_size(path,error);
    if (error || size > limit) return std::nullopt;
    std::ifstream input(path,std::ios::binary);
    if (!input) return std::nullopt;
    std::string contents(static_cast<std::size_t>(size),'\0');
    input.read(contents.data(),static_cast<std::streamsize>(contents.size()));
    if (!input && !contents.empty()) return std::nullopt;
    auto json = Json::parse(contents,nullptr,false);
    if (json.is_discarded() || !json.is_object()) return std::nullopt;
    return json;
}
inline bool writeAtomic(const fs::path& path, const Json& data, std::string& error) {
    std::error_code filesystemError;
    if (!path.parent_path().empty()) fs::create_directories(path.parent_path(),filesystemError);
    if (filesystemError) { error = "无法创建通信目录：" + filesystemError.message(); return false; }
    auto temporary = path; temporary += ".tmp-" + newId();
    std::string bytes;
    try { bytes = data.dump(); } catch (...) { error = "JSON 无法编码"; return false; }
    {
        std::ofstream output(temporary,std::ios::binary | std::ios::trunc);
        if (!output) { error = "无法写入通信目录"; return false; }
        output.write(bytes.data(),static_cast<std::streamsize>(bytes.size())); output.flush();
        if (!output) { output.close(); fs::remove(temporary,filesystemError); error = "通信文件写入失败"; return false; }
    }
#ifdef _WIN32
    if (!MoveFileExW(temporary.c_str(),path.c_str(),MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        auto code = GetLastError(); fs::remove(temporary,filesystemError); error = "通信文件发布失败（错误 " + std::to_string(code) + "）"; return false;
    }
#else
    fs::rename(temporary,path,filesystemError);
    if (filesystemError) { fs::remove(temporary,filesystemError); error = "通信文件发布失败"; return false; }
#endif
    return true;
}
struct State {
    bool connected = false;
    Json data = Json::object();
    std::string message = "等待游戏连接";
};
struct Reply {
    bool ok = false;
    bool uncertain = false;
    std::string message;
    Json request;
};
class IpcClient {
    fs::path directory_;
    struct Pending { Json request; Clock::time_point sent; };
    std::optional<Pending> pending_;
    std::chrono::milliseconds timeout_;
public:
    explicit IpcClient(fs::path directory, std::chrono::milliseconds timeout = std::chrono::seconds(8)) : directory_(std::move(directory)),timeout_(timeout) {}
    const fs::path& directory() const { return directory_; }
    bool busy() const { return pending_.has_value(); }
    State state() const {
        State result;
        std::error_code error;
        auto modified = fs::last_write_time(directory_ / "state.json",error);
        if (error) return result;
        double age = std::chrono::duration<double>(fs::file_time_type::clock::now() - modified).count();
        if (age >= 10 || age < -2) { result.message = "游戏连接已中断，旧读数已清空"; return result; }
        auto data = readJson(directory_ / "state.json");
        if (!data) { result.message = "游戏状态 JSON 暂不可读取"; return result; }
        if (!integer(item(*data,"protocol"),1,1)) { result.message = "游戏接口版本不匹配"; return result; }
        if (!yes(item(*data,"ready"))) { result.message = text(*data,"message","游戏接口尚未就绪"); return result; }
        if (!item(*data,"features").is_object()) { result.message = "游戏状态缺少能力信息"; return result; }
        result.connected = true; result.data = std::move(*data); result.message = "游戏已连接"; return result;
    }
    bool submit(const Json& source, bool allowed, std::string& message) {
        if (busy()) { message = "正在等待上一项操作确认"; return false; }
        if (!allowed) { message = "已暂停修改，请打开“允许修改”"; return false; }
        auto snapshot = state();
        if (!snapshot.connected) { message = snapshot.message; return false; }
        Json request;
        if (!validateRequest(source,snapshot.data,request,message)) return false;
        request["protocol"] = 1; request["id"] = newId();
        if (!writeAtomic(directory_ / "request.json",request,message)) return false;
        pending_ = Pending{request,Clock::now()}; message = "操作已提交，等待游戏确认…"; return true;
    }
    std::optional<Reply> poll() {
        if (!pending_) return std::nullopt;
        auto response = readJson(directory_ / "response.json");
        if (response && item(*response,"id") == item(pending_->request,"id") && item(*response,"ok").is_boolean()) {
            Reply reply{response->at("ok").get<bool>(),false,text(*response,"message","游戏已返回操作结果"),pending_->request};
            pending_.reset(); return reply;
        }
        if (Clock::now() - pending_->sent >= timeout_) {
            Reply reply{false,true,"操作确认超时，结果未知；请查看游戏新状态后再操作",pending_->request};
            pending_.reset(); return reply;
        }
        return std::nullopt;
    }
};
class Toggles {
    std::map<std::string,bool> values_;
public:
    bool value(const std::string& action) const { auto p=values_.find(action); return p!=values_.end() && p->second; }
    void sync(const Json& state) {
        for (const auto* name : {"card_max","card_boost","card_alcohol_unlock"}) {
            const auto& flag = item(state,std::string(name) + "_enabled");
            if (flag.is_boolean()) values_[name] = flag.get<bool>();
        }
    }
    void acknowledge(const Reply& reply) {
        const auto action = text(reply.request,"action");
        if (reply.ok && !reply.uncertain && item(reply.request,"enabled").is_boolean() &&
            (action == "card_max" || action == "card_boost" || action == "card_alcohol_unlock")) values_[action] = reply.request["enabled"].get<bool>();
    }
};

inline int runSelfTest(const fs::path& reportPath) {
    Json report = {{"ok",false},{"game_runtime_tested",false},{"native_ui_interaction_tested",false},{"game_requests_sent",0}};
#ifdef _WIN32
    report["platform"] = "windows";
#else
    report["platform"] = "non_windows_host_core_test";
#endif
    Json failures = Json::array();
    fs::path temporary;
    auto check = [&](bool condition,const std::string& name) { report[name]=condition; if (!condition) failures.push_back(name); };
    try {
        temporary = fs::temp_directory_path() / ("pukey-trainer-test-" + newId());
        IpcClient ipc(temporary,std::chrono::milliseconds(120));
        Toggles toggles;
        std::string error;
        check(!ipc.state().connected,"missing_state_disconnected");
        Json fixture = {{"protocol",1},{"ready",true},{"features",Json::object()},
            {"drinks",Json::array({{{"id","left"},{"name","左杯"}},{{"id","center"},{"name","中杯"}},{{"id","right"},{"name","右杯"}}})},
            {"cards",Json::array({{{"id","test/card"},{"name","隔离测试卡"}}})},
            {"rules",Json::array({{{"id","test/rule"},{"name","隔离测试规则"},{"enabled",true},{"fields",Json::array({{{"id","chance"},{"name","概率"},{"value",0.5},{"min",0},{"max",1},{"integer",false}}})}}})},
            {"rule_capabilities",{{"add",true},{"remove",true},{"values",true}}},
            {"levels",Json::array({{{"id",3},{"name","第3关"},{"available",true}}})},
            {"card_max_enabled",false},{"card_boost_enabled",false},{"card_alcohol_unlock_enabled",false}};
        for (const auto& entry : actionFeatures()) fixture["features"][entry.second]=true;
        if (!writeAtomic(temporary/"state.json",fixture,error)) throw std::runtime_error(error);
        check(ipc.state().connected,"valid_state_connected");
        check(ipc.submit({{"action","alcohol"},{"drink_id","center"},{"value",-5}},true,error),"signed_alcohol_submitted");
        auto request = readJson(temporary/"request.json");
        check(request && (*request)["drink_id"]=="center" && (*request)["value"]==-5 && (*request)["protocol"]==1,"real_request_json_center_minus5");
        check(!ipc.submit({{"action","coins"},{"value",1}},true,error),"one_request_in_flight");
        writeAtomic(temporary/"response.json",{{"id","wrong-id"},{"ok",true}},error);
        check(!ipc.poll() && ipc.busy(),"unrelated_ack_ignored");
        writeAtomic(temporary/"response.json",{{"id",(*request)["id"]},{"ok",false},{"message","隔离后端拒绝"}},error);
        auto rejected = ipc.poll(); check(rejected && !rejected->ok && rejected->message=="隔离后端拒绝","backend_error_not_false_success");
        bool ranges=true;
        for (auto value : {-100,100}) ranges = !ipc.submit({{"action","alcohol"},{"drink_id","center"},{"value",value}},true,error) && ranges;
        ranges = !ipc.submit({{"action","alcohol"},{"drink_id","center"},{"value",1.5}},true,error) && ranges;
        std::int64_t parsed=0; ranges = ranges && parseInteger("-99",-99,99,parsed) && parsed==-99 && !parseInteger("1.5",-99,99,parsed);
        check(ranges,"signed_integer_ranges_enforced");
        std::vector<Json> requests = {
            {{"action","coins"},{"value",999}},{{"action","give_card"},{"card_id","test/card"},{"count",2}},
            {{"action","hand_limit"},{"value",1000}},{{"action","max_health"},{"who","player"},{"value",5}},
            {{"action","max_alcohol"},{"who","player"},{"value",99}},{{"action","max_alcohol"},{"who","opponent"},{"value",66}},
            {{"action","card_max"},{"enabled",true}},{{"action","card_boost"},{"enabled",true}},{{"action","card_alcohol_unlock"},{"enabled",true}},
            {{"action","rules_catalog"}},{{"action","rules"},{"rule_id","test/rule"},{"enabled",false}},
            {{"action","rule_value"},{"rule_id","test/rule"},{"field_id","chance"},{"value",0.75}},{{"action","level"},{"level_id",3}}};
        bool roundtrips=true;
        for (const auto& command : requests) {
            bool sent=ipc.submit(command,true,error); auto written=readJson(temporary/"request.json");
            if (!sent || !written || item(*written,"action")!=item(command,"action")) { roundtrips=false; break; }
            if (item(command,"enabled").is_boolean()) check(!toggles.value(text(command,"action")),"toggle_not_confirmed_by_file_write_"+text(command,"action"));
            writeAtomic(temporary/"response.json",{{"id",(*written)["id"]},{"ok",true},{"message","隔离确认"}},error);
            auto ack=ipc.poll(); if (!ack || !ack->ok) { roundtrips=false; break; } toggles.acknowledge(*ack);
        }
        check(roundtrips,"all_action_json_ack_roundtrips");
        check(toggles.value("card_max") && toggles.value("card_boost") && toggles.value("card_alcohol_unlock"),"checkbox_confirmed_only_after_ack");
        toggles.sync(fixture); check(!toggles.value("card_max") && !toggles.value("card_boost") && !toggles.value("card_alcohol_unlock"),"checkbox_corrected_by_backend_state");
        Json disabled=fixture; disabled["features"]["cards"]=false; writeAtomic(temporary/"state.json",disabled,error);
        check(!ipc.submit({{"action","give_card"},{"card_id","test/card"},{"count",1}},true,error),"false_capability_rejected");
        writeAtomic(temporary/"state.json",fixture,error);
        check(!ipc.submit({{"action","coins"},{"value",3}},false,error),"global_modify_gate");
        Json noRuleCap=fixture; noRuleCap["rule_capabilities"]["remove"]=false; writeAtomic(temporary/"state.json",noRuleCap,error);
        check(!ipc.submit({{"action","rules"},{"rule_id","test/rule"},{"enabled",false}},true,error),"fine_rule_capability_gate");
        writeAtomic(temporary/"state.json",fixture,error);
        check(!ipc.submit({{"action","rule_value"},{"rule_id","test/rule"},{"field_id","chance"},{"value",2}},true,error),"dynamic_rule_range_gate");
        check(!ipc.submit({{"action","max_health"},{"who","opponent"},{"value",1}},true,error),"no_fake_opponent_lp");
        fs::last_write_time(temporary/"state.json",fs::file_time_type::clock::now()-std::chrono::seconds(11));
        check(!ipc.state().connected && !ipc.submit({{"action","coins"},{"value",3}},true,error),"stale_state_disables_commands");
        writeAtomic(temporary/"state.json",fixture,error);
        check(ipc.submit({{"action","card_max"},{"enabled",true}},true,error),"timeout_request_submitted");
        std::this_thread::sleep_for(std::chrono::milliseconds(150)); auto timeout=ipc.poll();
        check(timeout && !timeout->ok && timeout->uncertain && !ipc.busy(),"timeout_is_unknown_not_success");
        if (timeout) toggles.acknowledge(*timeout);
        check(!toggles.value("card_max"),"timeout_does_not_enable_checkbox");
        check(degrees(-99)=="-99°","negative_glass_display_unclamped");
    } catch (const std::exception& failure) { failures.push_back(failure.what()); }
    report["failures"]=failures; report["ok"]=failures.empty(); report["isolated_ipc_only"]=true;
    std::string error; bool saved=writeAtomic(reportPath,report,error);
    if (!temporary.empty()) { std::error_code ec; fs::remove_all(temporary,ec); }
    return saved && failures.empty() ? 0 : 1;
}
} // namespace trainer
