module("luci.controller.kms", package.seeall)

local LOG_FILE = "/tmp/vlmcsd.log"
local CLEAR_MARKER = "/tmp/kms.clients.cleared_at"

local function send_json(data)
	local http = require "luci.http"
	http.header("Cache-Control", "no-store, no-cache, must-revalidate, max-age=0")
	http.header("Pragma", "no-cache")
	http.header("Expires", "0")
	http.prepare_content("application/json; charset=utf-8")
	http.write_json(data)
end

local function trim(s)
	local r = tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")
	return r
end

local function shell_quote(s)
	return "'" .. tostring(s or ""):gsub("'", "'\\''") .. "'"
end

local function read_proc_text(path)
	local f = io.open(path, "r")
	if not f then return nil end
	local content = f:read("*a")
	f:close()
	return content
end

local function get_lan_ip(cur)
	local sys = require "luci.sys"
	local out = trim(sys.exec("ubus call network.interface.lan status 2>/dev/null | jsonfilter -e '@[\"ipv4-address\"][0].address' 2>/dev/null | head -n 1"))
	if out ~= "" then return out end
	local ip = trim(cur:get("network", "lan", "ipaddr") or "")
	if ip ~= "" then
		return (ip:gsub("/.*$", ""):match("%S+") or "192.168.1.1")
	end
	return "192.168.1.1"
end

local function get_local_domain(cur)
	local d = trim(cur:get("kms", "main", "domain") or "")
	d = d:gsub("[^%w%._%-]", "")
	if d == "" then
		d = trim(cur:get("dhcp", "@dnsmasq[0]", "domain") or "")
		d = d:gsub("[^%w%._%-]", "")
	end
	if d == "" then d = "lan" end
	return d
end

local function get_kms_fqdn(cur, domain)
	local h = trim(cur:get("kms", "main", "hostname") or "")
	h = h:gsub("[^%w%._%-]", "")
	if h == "" then h = "kms" end
	if h:find("%.") then
		return h
	end
	return h .. "." .. domain
end

local function get_port(cur)
	local p = tonumber(cur:get("kms", "main", "port") or "1688") or 1688
	if p < 1 or p > 65535 then p = 1688 end
	return math.floor(p)
end

local function format_uptime(secs)
	if not secs or secs < 0 then return nil end
	secs = math.floor(secs)
	local days = math.floor(secs / 86400)
	local hours = math.floor((secs % 86400) / 3600)
	local mins = math.floor((secs % 3600) / 60)
	local s = secs % 60
	if days > 0 then
		return string.format("%d天 %02d:%02d:%02d", days, hours, mins, s)
	elseif hours > 0 then
		return string.format("%d小时 %d分%02d秒", hours, mins, s)
	elseif mins > 0 then
		return string.format("%d分%02d秒", mins, s)
	else
		return string.format("%d秒", s)
	end
end

local function get_service_pid()
	local sys = require "luci.sys"
	local ok, ubus = pcall(require, "ubus")
	if ok and ubus then
		local conn = ubus.connect()
		if conn then
			local svc = conn:call("service", "list", { name = "kms" })
			conn:close()
			if type(svc) == "table" and type(svc.kms) == "table" and type(svc.kms.instances) == "table" then
				for _, inst in pairs(svc.kms.instances) do
					if inst.running and tonumber(inst.pid) then
						return tonumber(inst.pid)
					end
				end
			end
		end
	end
	local pid = tonumber(trim(sys.exec("pidof vlmcsd 2>/dev/null | awk '{print $1}'")))
	return pid
end

local function get_proc_uptime(pid)
	if not pid then return nil end
	local sys = require "luci.sys"
	local up_raw = read_proc_text("/proc/uptime")
	local stat_raw = read_proc_text(string.format("/proc/%d/stat", pid))
	if not up_raw or not stat_raw then return nil end
	local sys_up = tonumber(up_raw:match("^([%d%.]+)"))
	local after_comm = stat_raw:match("%) (.+)$")
	if not sys_up or not after_comm then return nil end
	local fields = {}
	for tok in after_comm:gmatch("%S+") do
		fields[#fields + 1] = tok
	end
	local start_ticks = tonumber(fields[20])
	if not start_ticks then return nil end
	local hz = tonumber(trim(sys.exec("getconf CLK_TCK 2>/dev/null"))) or 100
	if hz <= 0 then hz = 100 end
	local elapsed = math.floor(sys_up - (start_ticks / hz))
	if elapsed < 0 then elapsed = 0 end
	return elapsed
end

local function check_tcp_port(host, port)
	local ok, ni = pcall(require, "nixio")
	if not ok or not ni or not ni.connect then
		return false, "nixio unavailable"
	end
	local sock, err = ni.connect(host, tonumber(port) or 1688)
	if not sock then
		return false, tostring(err or "connection refused")
	end
	sock:close()
	return true, "TCP connected"
end

local function build_device_map(cur)
	local fs = require "nixio.fs"
	local by_ip = {}

	local arp = read_proc_text("/proc/net/arp") or ""
	for line in arp:gmatch("[^\r\n]+") do
		local ip, _, flags, mac = line:match("^(%S+)%s+%S+%s+(%S+)%s+(%S+)")
		if ip and ip:match("^%d+%.%d+%.%d+%.%d+$") and mac and mac ~= "00:00:00:00:00:00" then
			by_ip[ip] = by_ip[ip] or { ip = ip }
			by_ip[ip].mac = mac:upper()
			if flags ~= "0x0" then
				by_ip[ip].online = true
			end
		end
	end

	local lease_files = { "/tmp/dhcp.leases", "/var/dhcp.leases" }
	for _, lf in ipairs(lease_files) do
		local content = fs.readfile(lf)
		if content then
			for line in content:gmatch("[^\r\n]+") do
				local _, mac, ip, host = line:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%S+)")
				if ip and ip:match("^%d+%.%d+%.%d+%.%d+$") then
					by_ip[ip] = by_ip[ip] or { ip = ip }
					if not by_ip[ip].mac and mac and mac ~= "00:00:00:00:00:00" then
						by_ip[ip].mac = mac:upper()
					end
					if not by_ip[ip].name and host and host ~= "*" then
						by_ip[ip].name = host
					end
				end
			end
		end
	end

	cur:foreach("dhcp", "host", function(s)
		if s.ip and s.name and s.name ~= "" then
			by_ip[s.ip] = by_ip[s.ip] or { ip = s.ip }
			if not by_ip[s.ip].name then
				by_ip[s.ip].name = s.name
			end
			if not by_ip[s.ip].mac and s.mac and s.mac ~= "" then
				by_ip[s.ip].mac = tostring(s.mac):upper()
			end
		end
	end)

	local hosts_raw = fs.readfile("/etc/hosts") or ""
	for line in hosts_raw:gmatch("[^\r\n]+") do
		local ip, host = line:match("^%s*(%d+%.%d+%.%d+%.%d+)%s+(%S+)")
		if ip and host and ip ~= "127.0.0.1" then
			by_ip[ip] = by_ip[ip] or { ip = ip }
			if not by_ip[ip].name then
				by_ip[ip].name = host
			end
		end
	end

	return by_ip
end

local function parse_clear_cutoff()
	local fs = require "nixio.fs"
	local raw = fs.readfile(CLEAR_MARKER)
	return tonumber(trim(raw or "")) or 0
end

local function parse_timestamp_sec(ts_str)
	if not ts_str or ts_str == "" then return nil end
	local y, m, d, hh, mm, ss = ts_str:match("(%d+)-(%d+)-(%d+)%s+(%d+):(%d+):(%d+)")
	if y then
		return os.time({
			year = tonumber(y), month = tonumber(m), day = tonumber(d),
			hour = tonumber(hh), min = tonumber(mm), sec = tonumber(ss)
		})
	end
	local months = {
		Jan = 1, Feb = 2, Mar = 3, Apr = 4, May = 5, Jun = 6,
		Jul = 7, Aug = 8, Sep = 9, Oct = 10, Nov = 11, Dec = 12
	}
	local mon_s, day_s, h_s, m_s, s_s, yr_s = ts_str:match("(%a%a%a)%s+(%d+)%s+(%d+):(%d+):(%d+)%s+(%d%d%d%d)")
	if not mon_s then
		mon_s, day_s, h_s, m_s, s_s = ts_str:match("(%a%a%a)%s+(%d+)%s+(%d+):(%d+):(%d+)")
	end
	if mon_s and months[mon_s] then
		local now_t = os.date("*t")
		return os.time({
			year = tonumber(yr_s) or now_t.year,
			month = months[mon_s],
			day = tonumber(day_s),
			hour = tonumber(h_s),
			min = tonumber(m_s),
			sec = tonumber(s_s)
		})
	end
	return nil
end

local function format_ts_sec(ts_sec, fallback)
	if ts_sec then
		return os.date("%Y-%m-%d %H:%M:%S", ts_sec)
	end
	return fallback or "-"
end

local function is_loopback_ip(ip)
	return not ip or ip == "127.0.0.1" or ip == "::1" or ip:match("^127%.") ~= nil
end

local function get_tz_offset(cur)
	local fs = require "nixio.fs"
	local sys = require "luci.sys"
	local tz = trim(fs.readfile("/etc/TZ") or fs.readfile("/tmp/TZ") or "")
	if tz == "" and cur then
		tz = trim(cur:get("system", "@system[0]", "timezone") or "")
		if tz == "" or tz == "UTC" then
			local zn = trim(cur:get("system", "@system[0]", "zonename") or "")
			if zn:find("Shanghai") or zn:find("Chongqing") or zn:find("Beijing") or zn:find("Hong_Kong") or zn:find("Taipei") or zn:find("Macau") then
				tz = "CST-8"
			end
		end
	end
	if tz == "" then return 0 end
	local wall_now = trim(sys.exec(string.format("TZ=%s date '+%%Y-%%m-%%d %%H:%%M:%%S' 2>/dev/null", shell_quote(tz))))
	local wall_sec = parse_timestamp_sec(wall_now)
	if not wall_sec then return 0 end
	return wall_sec - os.time()
end

local function scan_clients(cur, domain, port)
	local fs = require "nixio.fs"
	local sys = require "luci.sys"
	local dev_map = build_device_map(cur)
	local cutoff = parse_clear_cutoff()
	local tz_offset = get_tz_offset(cur)
	local clients_by_ip = {}
	local events = {}

	local function record_activation(ip, machine, product, proto, ts_str, ts_sec, skip)
		local epoch = ts_sec and (ts_sec - tz_offset) or nil
		local is_skipped = skip or (epoch and cutoff > 0 and epoch <= cutoff)
		if is_skipped or is_loopback_ip(ip) or machine == "kms-selfcheck" then
			return
		end
		local prod = trim(product)
		if prod == "" or prod == "Unknown" then
			prod = "Windows / Office"
		end
		local cmp_ts = epoch or ts_sec or 0
		local rec = clients_by_ip[ip] or {
			ip = ip,
			count = 0,
			products = {},
			last_seen = format_ts_sec(ts_sec, ts_str),
			last_ts = cmp_ts,
			last_epoch = epoch,
			source = "KMS 协议激活"
		}
		rec.count = rec.count + 1
		if cmp_ts >= (rec.last_ts or 0) then
			rec.last_ts = cmp_ts
			rec.last_epoch = epoch
			rec.last_seen = format_ts_sec(ts_sec, ts_str)
		end
		if machine and machine ~= "" then
			rec.machine = machine
		end
		rec.last_product = prod
		rec.last_proto = (proto and proto ~= "") and proto or "KMS"
		rec.products[prod] = true
		clients_by_ip[ip] = rec

		events[#events + 1] = {
			time = format_ts_sec(ts_sec, ts_str),
			ip = ip,
			machine = machine or "",
			product = prod,
			proto = rec.last_proto,
			source = "KMS 激活"
		}
	end

	local log_raw = fs.readfile(LOG_FILE) or ""
	local active_ip = nil
	local active_peer = nil
	local active_ts = ""
	local active_ts_sec = 0
	local pending = nil

	local function flush_pending()
		if pending and active_ip then
			local prod = pending.product
			if not prod or prod == "" or prod == "Unknown" then
				prod = pending.app
			end
			record_activation(
				active_ip,
				pending.machine,
				prod,
				pending.proto,
				pending.ts or active_ts,
				pending.ts_sec or active_ts_sec,
				pending.skip
			)
		end
		pending = nil
	end

	for line in log_raw:gmatch("[^\r\n]+") do
		local ts = line:match("^(%d%d%d%d%-%d%d%-%d%d%s+%d%d:%d%d:%d%d):")
		local body = ts and line:sub(#ts + 3) or line
		body = trim(body)

		local ts_sec = ts and parse_timestamp_sec(ts) or nil
		local epoch_line = ts_sec and (ts_sec - tz_offset) or nil
		local skip = epoch_line and cutoff > 0 and epoch_line <= cutoff

		local acc_v4 = body:match("connection accepted:%s*(%d+%.%d+%.%d+%.%d+:%d+)")
		local acc_v6 = body:match("connection accepted:%s*(%[[^%]]+%]:%d+)")
		if acc_v4 or acc_v6 then
			local peer = acc_v4 or acc_v6
			local ip = acc_v4 and acc_v4:match("^(%d+%.%d+%.%d+%.%d+):") or acc_v6:match("^%[([^%]]+)%]:")
			if ip then
				ip = ip:gsub("^::ffff:", "")
			end
			if not is_loopback_ip(ip) then
				flush_pending()
				active_ip = ip
				active_peer = peer
				active_ts = ts or ""
				active_ts_sec = ts_sec or 0
			end
		elseif body:match("connection closed:") then
			local cls_peer = body:match("connection closed:%s*(%S+)%.?$")
			if cls_peer then cls_peer = cls_peer:gsub("%.$", "") end
			if active_peer and cls_peer == active_peer then
				flush_pending()
				active_ip = nil
				active_peer = nil
			end
		elseif body:match("^<<<%s+Incoming KMS request") then
			flush_pending()
			if active_ip and not is_loopback_ip(active_ip) then
				pending = {
					ts = ts or active_ts,
					ts_sec = ts_sec or active_ts_sec,
					skip = skip,
					proto = "KMS"
				}
			end
		elseif body:match("^>>>%s+Sending response") then
			flush_pending()
		elseif pending then
			local pv = body:match("^Protocol version%s*:%s*([%d%.]+)")
			local app = body:match("^Application ID%s*:%s*%S+%s*%((.+)%)")
			local sku = body:match("^SKU ID[^:]*:%s*%S+%s*%((.+)%)")
			local ws = body:match("^Workstation name%s*:%s*(.+)$")
			if pv then
				pending.proto = "v" .. pv
			elseif app then
				pending.app = trim(app)
			elseif sku then
				pending.product = trim(sku)
			elseif ws then
				pending.machine = trim(ws)
			end
		else
			local proto, machine, product = body:match("^KMS%s+(v[%d%.]+)%s+request%s+from%s+(%S+)%s+for%s+(.+)$")
			if proto and machine and product and active_ip then
				record_activation(active_ip, machine, product, proto, ts or active_ts, ts_sec or active_ts_sec, skip)
			end
		end
	end
	flush_pending()

	local srv_needle = "_vlmcs._tcp." .. domain
	local dns_cmd = "(logread -e '_vlmcs._tcp' 2>/dev/null; grep -Fi '_vlmcs._tcp' /var/log/dnsmasq* /tmp/dnsmasq.log /tmp/log/dnsmasq* 2>/dev/null) | tail -n 120"
	local dns_out = sys.exec(dns_cmd) or ""
	for line in dns_out:gmatch("[^\r\n]+") do
		if line:find(srv_needle, 1, true) or line:find("_vlmcs._tcp", 1, true) then
			local ip = line:match("from%s+(%d+%.%d+%.%d+%.%d+)")
			local raw_ts = line:match("(%a%a%a%s+%d+%s+%d+:%d+:%d+%s+%d%d%d%d)")
				or line:match("(%d%d%d%d%-%d%d%-%d%d%s+%d+:%d+:%d+)")
				or line:match("(%a%a%a%s+%d+%s+%d+:%d+:%d+)")
			local dns_ts_sec = parse_timestamp_sec(raw_ts)
			local dns_epoch = dns_ts_sec and (dns_ts_sec - tz_offset) or nil
			local skip_dns = dns_epoch and cutoff > 0 and dns_epoch <= cutoff
			if not dns_ts_sec and cutoff > 0 then
				skip_dns = true
			end
			if ip and ip ~= "127.0.0.1" and not skip_dns then
				local rec = clients_by_ip[ip]
				if not rec then
					rec = {
						ip = ip,
						count = 1,
						products = {},
						last_ts = dns_epoch or dns_ts_sec or 0,
						last_epoch = dns_epoch,
						last_seen = format_ts_sec(dns_ts_sec, raw_ts or "近期"),
						last_product = "DNS SRV 自动发现 (_vlmcs._tcp)",
						last_proto = "DNS SRV",
						source = "DNS 自动发现"
					}
					clients_by_ip[ip] = rec
				elseif not rec.last_product then
					rec.last_product = "DNS SRV 自动发现"
					rec.source = "DNS + KMS"
				end
			end
		end
	end

	local list = {}
	for ip, rec in pairs(clients_by_ip) do
		local dev = dev_map[ip] or {}
		local prod_list = {}
		for p, _ in pairs(rec.products) do
			prod_list[#prod_list + 1] = p
		end
		table.sort(prod_list)
		list[#list + 1] = {
			ip = ip,
			mac = dev.mac or "-",
			name = rec.machine or dev.name or "局域网设备",
			lease_name = dev.name or "",
			online = dev.online or false,
			count = rec.count > 0 and rec.count or 1,
			last_ts = rec.last_ts or 0,
			last_epoch = rec.last_epoch,
			last_seen = rec.last_seen ~= "" and rec.last_seen or "-",
			last_product = rec.last_product or "KMS TCP 连接",
			products = prod_list,
			proto = rec.last_proto or "KMS",
			source = rec.source
		}
	end

	table.sort(list, function(a, b)
		if (a.last_ts or 0) ~= (b.last_ts or 0) then
			return (a.last_ts or 0) > (b.last_ts or 0)
		end
		if a.last_seen ~= b.last_seen then
			return a.last_seen > b.last_seen
		end
		return a.ip < b.ip
	end)

	local total_requests = 0
	for _, item in ipairs(list) do
		total_requests = total_requests + item.count
	end

	return {
		clients = list,
		device_count = #list,
		request_count = total_requests,
		recent_events = events
	}
end

local function check_dns_srv(domain, fqdn, port)
	local sys = require "luci.sys"
	local target_srv = "_vlmcs._tcp." .. domain
	local out = sys.exec(string.format("nslookup -type=srv %s 127.0.0.1 2>&1", shell_quote(target_srv))) or ""
	local ok = out:find(fqdn, 1, true) ~= nil or (out:find(tostring(port), 1, true) ~= nil and out:lower():find("service") ~= nil)
	if not ok then
		-- BusyBox nslookup on some firmwares cannot query SRV; verify dnsmasq's generated config instead
		local line = trim(sys.exec(string.format("grep -h %s /var/etc/dnsmasq.conf* /tmp/etc/dnsmasq.conf* 2>/dev/null | head -n 1",
			shell_quote("^srv-host=" .. target_srv .. ","))))
		if line ~= "" and line:find(fqdn, 1, true) and line:find("," .. tostring(port), 1, true)
			and trim(sys.exec("pidof dnsmasq 2>/dev/null")) ~= "" then
			return true, "dnsmasq: " .. line
		end
	end
	return ok, trim(out)
end

function index()
	local fs = require "nixio.fs"
	if not fs.access("/etc/config/kms") then
		return
	end

	local page = entry({ "admin", "services", "kms" }, cbi("kms"), _("KMS 激活"), 90)
	page.dependent = true

	entry({ "admin", "services", "kms", "status" }, call("action_status")).leaf = true
	entry({ "admin", "services", "kms", "toggle" }, call("action_toggle")).leaf = true
	entry({ "admin", "services", "kms", "restart" }, call("action_restart")).leaf = true
	entry({ "admin", "services", "kms", "diagnose" }, call("action_diagnose")).leaf = true
	entry({ "admin", "services", "kms", "clients" }, call("action_clients")).leaf = true
	entry({ "admin", "services", "kms", "clear_clients" }, call("action_clear_clients")).leaf = true
	entry({ "admin", "services", "kms", "logs" }, call("action_logs")).leaf = true
	entry({ "admin", "services", "kms", "clear_logs" }, call("action_clear_logs")).leaf = true
end

function action_status()
	local uci = require "luci.model.uci"
	local sys = require "luci.sys"
	local fs = require "nixio.fs"
	local cur = uci.cursor()
	local enabled = (cur:get("kms", "main", "enabled") or "1") == "1"
	local auto_dns = (cur:get("kms", "main", "auto_dns") or "1") == "1"
	local track_clients = (cur:get("kms", "main", "track_clients") or "1") == "1"
	local port = get_port(cur)
	local lan_ip = get_lan_ip(cur)
	local domain = get_local_domain(cur)
	local fqdn = get_kms_fqdn(cur, domain)
	local random_epid = cur:get("kms", "main", "random_epid") or "1"

	local pid = get_service_pid()
	local running = pid ~= nil
	local uptime_secs = running and get_proc_uptime(pid) or nil
	local port_open = false
	if running then
		port_open = check_tcp_port("127.0.0.1", port)
	end

	local srv_configured = trim(cur:get("dhcp", "kms_srv", "srv") or "") ~= ""
	local logq_active = (cur:get("dhcp", "@dnsmasq[0]", "logqueries") or "0") == "1"
	local tracker = scan_clients(cur, domain, port)
	local latest_client = tracker.clients[1]

	local arch = trim(sys.exec("uname -m 2>/dev/null"))
	if arch == "" then arch = "unknown" end
	local vlmcsd_ver = "Wind4/vlmcsd (svn1113) · " .. arch
	if fs.access("/usr/bin/vlmcsd") then
		local vout = trim(sys.exec("/usr/bin/vlmcsd -V 2>&1 | head -n 1"))
		if vout ~= "" then
			vlmcsd_ver = vout .. " (" .. arch .. ")"
		end
	end

	send_json({
		version = (function()
			local f = io.open("/usr/lib/opkg/info/luci-app-kms.control", "r")
			local v = f and f:read("*a"):match("Version:%s*(%S+)")
			if f then f:close() end
			return v or "1.0.8"
		end)(),
		engine_version = vlmcsd_ver,
		enabled = enabled,
		running = running,
		pid = pid,
		uptime_secs = uptime_secs,
		uptime_text = running and (format_uptime(uptime_secs) or "运行中") or "未运行",
		port = port,
		port_open = port_open,
		lan_ip = lan_ip,
		domain = domain,
		fqdn = fqdn,
		srv_record = "_vlmcs._tcp." .. domain,
		auto_dns = auto_dns,
		srv_configured = srv_configured,
		track_clients = track_clients,
		logqueries = logq_active,
		random_epid = random_epid,
		device_count = tracker.device_count,
		request_count = tracker.request_count,
		latest_client = latest_client
	})
end

local function wait_for_service_pid(expect_running)
	local ok, nixio = pcall(require, "nixio")
	local pid = get_service_pid()
	for _ = 1, 12 do
		if (expect_running and pid ~= nil) or ((not expect_running) and pid == nil) then
			return pid
		end
		if ok and nixio and nixio.nanosleep then
			nixio.nanosleep(0, 100000000)
		end
		pid = get_service_pid()
	end
	return pid
end

function action_toggle()
	local uci = require "luci.model.uci"
	local http = require "luci.http"
	local sys = require "luci.sys"
	local cur = uci.cursor()
	local target = trim(http.formvalue("state") or "")
	local cur_enabled = (cur:get("kms", "main", "enabled") or "1") == "1"
	local want
	if target == "1" or target == "start" then
		want = true
	elseif target == "0" or target == "stop" then
		want = false
	else
		want = not cur_enabled
	end

	cur:set("kms", "main", "enabled", want and "1" or "0")
	cur:commit("kms")

	if want then
		sys.call("/etc/init.d/kms enable >/dev/null 2>&1")
		sys.call("/etc/init.d/kms restart >/dev/null 2>&1")
	else
		sys.call("/etc/init.d/kms stop >/dev/null 2>&1")
	end

	local pid = wait_for_service_pid(want)
	send_json({
		ok = true,
		enabled = want,
		running = pid ~= nil,
		pid = pid
	})
end

function action_restart()
	local uci = require "luci.model.uci"
	local sys = require "luci.sys"
	local cur = uci.cursor()
	cur:set("kms", "main", "enabled", "1")
	cur:commit("kms")
	sys.call("/etc/init.d/kms restart >/dev/null 2>&1")
	local pid = wait_for_service_pid(true)
	send_json({
		ok = pid ~= nil,
		running = pid ~= nil,
		pid = pid
	})
end

function action_diagnose()
	local uci = require "luci.model.uci"
	local sys = require "luci.sys"
	local fs = require "nixio.fs"
	local cur = uci.cursor()
	local port = get_port(cur)
	local lan_ip = get_lan_ip(cur)
	local domain = get_local_domain(cur)
	local fqdn = get_kms_fqdn(cur, domain)
	local pid = get_service_pid()
	local running = pid ~= nil

	local tcp_ok, tcp_msg = check_tcp_port("127.0.0.1", port)
	local vlmcs_out = ""
	local vlmcs_ok = false
	if fs.access("/usr/bin/vlmcs") then
		vlmcs_out = trim(sys.exec(string.format("/usr/bin/vlmcs -6 -i 4 -n 1 -w kms-selfcheck 127.0.0.1:%d 2>&1", port)))
		vlmcs_ok = vlmcs_out:lower():find("successful") ~= nil
	else
		vlmcs_out = "/usr/bin/vlmcs 未安装"
	end

	local dns_ok, dns_out = check_dns_srv(domain, fqdn, port)
	local dns_vlmcs_ok = false
	local dns_vlmcs_out = ""
	if dns_ok and fs.access("/usr/bin/vlmcs") then
		dns_vlmcs_out = trim(sys.exec(string.format("/usr/bin/vlmcs -6 -n 1 -w kms-selfcheck %s 2>&1", shell_quote("." .. domain))))
		dns_vlmcs_ok = dns_vlmcs_out:lower():find("successful") ~= nil
	end

	local epid = vlmcs_out:match("%->%s*([%d%-%.]+)") or vlmcs_out:match("ePID.-:%s*([%d%-%.]+)") or ""
	local kms_ver = vlmcs_out:match("%(KMS%s+(V%d+)%)") or ""

	send_json({
		ok = running and tcp_ok and vlmcs_ok,
		checks = {
			{
				name = "vlmcsd 引擎进程",
				ok = running,
				detail = running and string.format("正在运行 (PID %d)", pid) or "进程未运行，请点击启动服务"
			},
			{
				name = string.format("TCP %d 端口监听", port),
				ok = tcp_ok,
				detail = tcp_ok and string.format("127.0.0.1:%d / %s:%d 连接正常", port, lan_ip, port) or tcp_msg
			},
			{
				name = "vlmcs 真实 KMS 协议握手",
				ok = vlmcs_ok,
				detail = vlmcs_ok and ("KMS " .. (kms_ver ~= "" and kms_ver or "RPC") .. " 激活应答成功" .. (epid ~= "" and (" · ePID: " .. epid) or "")) or (vlmcs_out ~= "" and vlmcs_out or "握手失败")
			},
			{
				name = string.format("DNS SRV 自动发现 (_vlmcs._tcp.%s)", domain),
				ok = dns_ok,
				detail = dns_ok and string.format("已解析 -> %s:%d (局域网支持免配置自动激活)", fqdn, port) or "未检测到 SRV 解析记录，请在基本设置中启用 DNS SRV"
			}
		},
		vlmcs_raw = vlmcs_out,
		dns_raw = dns_out,
		dns_vlmcs_ok = dns_vlmcs_ok,
		dns_vlmcs_raw = dns_vlmcs_out
	})
end

function action_clients()
	local uci = require "luci.model.uci"
	local cur = uci.cursor()
	local domain = get_local_domain(cur)
	local port = get_port(cur)
	send_json(scan_clients(cur, domain, port))
end

function action_clear_clients()
	local fs = require "nixio.fs"
	fs.writefile(CLEAR_MARKER, tostring(os.time()) .. "\n")
	send_json({ ok = true })
end

function action_logs()
	local fs = require "nixio.fs"
	local content = fs.readfile(LOG_FILE) or ""
	local lines = {}
	for line in content:gmatch("[^\r\n]+") do
		lines[#lines + 1] = line
	end
	local total = #lines
	local tail = {}
	local start_idx = math.max(1, total - 150 + 1)
	for i = start_idx, total do
		tail[#tail + 1] = lines[i]
	end
	send_json({
		ok = true,
		total = total,
		text = table.concat(tail, "\n")
	})
end

function action_clear_logs()
	local fs = require "nixio.fs"
	fs.writefile(LOG_FILE, "")
	fs.writefile(CLEAR_MARKER, tostring(os.time()) .. "\n")
	send_json({ ok = true })
end
