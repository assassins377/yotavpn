// Local, independent WFP session. Closing the terminal removes our filters.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <iphlpapi.h>
#include <objbase.h>
#include <initguid.h>
#include <fwpmu.h>
#include <iostream>
#include <string>
#include <vector>
#include <stdexcept>
#include <initializer_list>

static void check(DWORD status) {
  if (status != ERROR_SUCCESS) throw std::runtime_error("Windows error " + std::to_string(status));
}

static UINT64 tunnel() {
  PMIB_UNICASTIPADDRESS_TABLE table = nullptr;
  check(GetUnicastIpAddressTable(AF_INET, &table));
  UINT64 found = 0;
  unsigned count = 0;
  for (ULONG i = 0; i < table->NumEntries; ++i) {
    const auto& row = table->Table[i];
    if (ntohl(row.Address.Ipv4.sin_addr.s_addr) != 0xac130001 || row.OnLinkPrefixLength != 30) continue;
    MIB_IF_ROW2 nic{};
    nic.InterfaceLuid = row.InterfaceLuid;
    if (GetIfEntry2(&nic) == NO_ERROR && nic.OperStatus == IfOperStatusUp &&
        (nic.Type == IF_TYPE_PROP_VIRTUAL || nic.Type == IF_TYPE_TUNNEL)) {
      found = row.InterfaceLuid.Value;
      ++count;
    }
  }
  FreeMibTable(table);
  if (count != 1) throw std::runtime_error("Connect YotaVPN TUN first (expected one virtual 172.19.0.1/30)");
  return found;
}

static FWPM_FILTER_CONDITION0 match(GUID key, FWP_DATA_TYPE type, UINT32 value) {
  FWPM_FILTER_CONDITION0 c{};
  c.fieldKey = key;
  c.matchType = FWP_MATCH_EQUAL;
  c.conditionValue.type = type;
  if (type == FWP_UINT8) c.conditionValue.uint8 = static_cast<UINT8>(value);
  else if (type == FWP_UINT16) c.conditionValue.uint16 = static_cast<UINT16>(value);
  else c.conditionValue.uint32 = value;
  return c;
}

struct Session {
  HANDLE engine = nullptr;
  GUID sub{};
  ~Session() { if (engine) FwpmEngineClose0(engine); }

  void add(GUID layer, std::initializer_list<FWPM_FILTER_CONDITION0> tests) {
    std::vector<FWPM_FILTER_CONDITION0> conditions(tests);
    FWPM_FILTER0 filter{};
    filter.displayData.name = const_cast<wchar_t*>(L"YotaVPN temporary guard");
    filter.layerKey = layer;
    filter.subLayerKey = sub;
    filter.weight.type = FWP_UINT8;
    filter.weight.uint8 = tests.size() ? 12 : 1;
    filter.action.type = tests.size() ? FWP_ACTION_PERMIT : FWP_ACTION_BLOCK;
    filter.numFilterConditions = static_cast<UINT32>(conditions.size());
    filter.filterCondition = conditions.empty() ? nullptr : conditions.data();
    check(FwpmFilterAdd0(engine, &filter, nullptr, nullptr));
  }

  void arm(UINT64 luid, UINT32 host, UINT16 port, bool validateOnly = false) {
    FWPM_SESSION0 session{};
    session.flags = FWPM_SESSION_FLAG_DYNAMIC;
    check(FwpmEngineOpen0(nullptr, RPC_C_AUTHN_WINNT, nullptr, &session, &engine));
    check(FwpmTransactionBegin0(engine, 0));
    check(CoCreateGuid(&sub));
    FWPM_SUBLAYER0 group{};
    group.subLayerKey = sub;
    group.displayData.name = const_cast<wchar_t*>(L"YotaVPN temporary guard");
    group.weight = 0x8000;
    check(FwpmSubLayerAdd0(engine, &group, nullptr));
    auto local = match(FWPM_CONDITION_IP_LOCAL_INTERFACE, FWP_UINT64, 0);
    local.conditionValue.uint64 = &luid;
    auto loop = match(FWPM_CONDITION_FLAGS, FWP_UINT32, FWP_CONDITION_FLAG_IS_LOOPBACK);
    loop.matchType = FWP_MATCH_FLAGS_ALL_SET;
    auto proto = [](UINT32 p) { return match(FWPM_CONDITION_IP_PROTOCOL, FWP_UINT8, p); };
    auto dest = [](UINT32 p) { return match(FWPM_CONDITION_IP_REMOTE_PORT, FWP_UINT16, p); };
    for (bool v6 : {false,true}) {
      auto layer = v6 ? FWPM_LAYER_OUTBOUND_TRANSPORT_V6 : FWPM_LAYER_OUTBOUND_TRANSPORT_V4;
      add(layer, {local});
      add(layer, {loop});
      add(layer, {proto(IPPROTO_UDP), match(FWPM_CONDITION_IP_LOCAL_PORT, FWP_UINT16, v6 ? 546 : 68), dest(v6 ? 547 : 67)});
      if (!v6) {
        for (auto p : {IPPROTO_TCP, IPPROTO_UDP})
          add(layer, {proto(p), match(FWPM_CONDITION_IP_REMOTE_ADDRESS, FWP_UINT32, host), dest(port)});
      } else {
        for (int type : {133,135,136})
          add(layer, {proto(IPPROTO_ICMPV6), match(FWPM_CONDITION_IP_LOCAL_PORT, FWP_UINT16, type)});
      }
      add(layer, {});
    }
    if (validateOnly) {
      check(FwpmTransactionAbort0(engine));
      return;
    }
    if (tunnel() != luid) throw std::runtime_error("Tunnel changed");
    check(FwpmTransactionCommit0(engine));
  }
};

int main(int argc, char** argv) try {
  if (argc == 2 && std::string(argv[1]) == "--self-test") {
    NET_LUID loop{};
    check(ConvertInterfaceIndexToLuid(1, &loop));
    Session dry;
    dry.arm(loop.Value, 0xc0000201, 443, true);
    std::cout << "WFP validation passed. Transaction aborted." << std::endl;
    return 0;
  }
  const bool ui = argc == 6 && std::string(argv[3]) == "--ui";
  if (!ui && argc != 3) throw std::runtime_error("Usage: yota-guard.exe SERVER_IPV4 PORT");
  IN_ADDR addr{};
  std::string number(argv[2]);
  if (InetPtonA(AF_INET, argv[1], &addr) != 1 || number.empty() || number.size() > 5 ||
      number.find_first_not_of("0123456789") != std::string::npos)
    throw std::runtime_error("Invalid IPv4 or port");
  auto ip = ntohl(addr.s_addr);
  auto port = std::stoul(number);
  if (!ip || (ip >> 24) == 127 || (ip >> 24) >= 224 || !port || port > 65535)
    throw std::runtime_error("Invalid IPv4 or port");
  if (ui) {
    const auto key = std::string("Local\\YotaGuard-") + argv[5];
    HANDLE ready = OpenEventA(EVENT_MODIFY_STATE, FALSE, (key + "-ready").c_str());
    HANDLE waits[] = {OpenEventA(SYNCHRONIZE, FALSE, (key + "-stop").c_str()),
                      OpenProcess(SYNCHRONIZE, FALSE, std::stoul(argv[4]))};
    if (!ready || !waits[0] || !waits[1] ||
        WaitForMultipleObjects(2, waits, FALSE, 0) != WAIT_TIMEOUT) return 1;
    Session guard;
    guard.arm(tunnel(), ip, static_cast<UINT16>(port));
    if (!SetEvent(ready)) return 1;
    WaitForMultipleObjects(2, waits, FALSE, INFINITE);
    return 0;
  }
  DWORD mode;
  if (!GetConsoleMode(GetStdHandle(STD_INPUT_HANDLE), &mode)) return 1;
  auto luid = tunnel();
  std::cout << "System-wide block except TUN, loopback, DHCP, IPv6 ND and TCP/UDP "
            << argv[1] << ":" << port << ". No remote sessions. Type LOCK to arm: ";
  std::string line;
  if (!std::getline(std::cin,line) || line != "LOCK") return 1;
  Session guard;
  guard.arm(luid,ip,static_cast<UINT16>(port));
  std::cout << "LOCKED. Keep this terminal open. Press Enter to unlock." << std::endl;
  std::getline(std::cin,line);
  return 0;
} catch (const std::exception& e) {
  std::cerr << "Guard disabled: " << e.what() << std::endl;
  return 1;
}
