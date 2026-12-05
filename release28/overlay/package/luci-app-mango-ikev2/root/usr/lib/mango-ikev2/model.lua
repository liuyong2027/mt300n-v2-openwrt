-- MIT. Pure IKEv2 client policy helpers shared by router and host tests.
local M = {}

local private = {
    '0.0.0.0/8', '10.0.0.0/8', '100.64.0.0/10', '127.0.0.0/8',
    '169.254.0.0/16', '172.16.0.0/12', '192.168.0.0/16', '224.0.0.0/3'
}

local function nonempty(v)
    return type(v) == 'string' and v ~= ''
end

function M.ip4(v)
    if type(v) ~= 'string' then return false end
    local ip, prefix = v:match('^([%d%.]+)/(%d+)$')
    if not ip then ip = v end
    local a, b, c, d = ip:match('^(%d+)%.(%d+)%.(%d+)%.(%d+)$')
    if not a then return false end
    for _, n in ipairs({a, b, c, d}) do
        if #n > 3 or tonumber(n) > 255 or (#n > 1 and n:sub(1, 1) == '0') then
            return false
        end
    end
    return not prefix or tonumber(prefix) <= 32
end

local function host(v)
    return type(v) == 'string' and #v > 0 and #v <= 253 and v:match('^[%w][%w%.%-]*$') ~= nil
end

function M.domain(v)
    return type(v) == 'string' and #v <= 253 and v:match('^[a-z0-9][a-z0-9%.%-]*%.[a-z][a-z]+$') ~= nil
end

local function escape(v)
    return (tostring(v):gsub('\\', '\\\\'):gsub('"', '\\"'))
end

-- Tunnel resolvers are never domestic. Router-originated queries use /32 routes
-- via xfrm; LAN queries are redirected to local dnsmasq first.
M.tunnel_dns = {'1.1.1.1', '8.8.8.8'}
M.domestic_dns = {'223.5.5.5', '119.29.29.29'}

local function parse_lans(raw)
    local list, seen = {}, {}
    raw = tostring(raw or 'br-lan')
    for name in raw:gmatch('%S+') do
        assert(#name <= 15 and name:match('^[%w_.%-]+$'), 'Invalid LAN device')
        if not seen[name] then
            seen[name] = true
            list[#list + 1] = name
        end
    end
    assert(#list >= 1 and #list <= 8, 'Invalid LAN device list')
    return list
end

local function nft_ifset(names)
    if #names == 1 then
        return '"' .. names[1] .. '"'
    end
    local parts = {}
    for _, name in ipairs(names) do parts[#parts + 1] = '"' .. name .. '"' end
    return '{ ' .. table.concat(parts, ', ') .. ' }'
end

local function direct_prefix(address)
    assert(type(address) == 'string', 'Invalid direct IPv4 address or prefix')
    -- LuCI accepts zero-padded octets. Parse them as decimal, just like LuCI.
    address = address:gsub('%d+', function(part)
        return #part <= 3 and tostring(tonumber(part)) or part
    end)
    assert(M.ip4(address), 'Invalid direct IPv4 address or prefix')
    local a, b, c, d, prefix = address:match('^(%d+)%.(%d+)%.(%d+)%.(%d+)/?(%d*)$')
    local bits = tonumber(prefix) or 32
    local octets = {tonumber(a), tonumber(b), tonumber(c), tonumber(d)}
    for i, octet in ipairs(octets) do
        local block = 2 ^ math.min(8, math.max(0, 8 * i - bits))
        octets[i] = math.floor(octet / block) * block
    end
    return string.format('%d.%d.%d.%d/%d', octets[1], octets[2], octets[3], octets[4], bits)
end

function M.policy(p)
    assert(p.mode == 'direct' or p.mode == 'split' or p.mode == 'global' or p.mode == 'gfw', 'Invalid mode')
    local lans = parse_lans(p.lan_device or 'br-lan')
    local ifid = tonumber(p.ifid or '42')
    assert(ifid and ifid == math.floor(ifid) and ifid >= 1 and ifid <= 65535, 'Invalid XFRM ifid')
    local mtu = tonumber(p.xfrm_mtu or '1280')
    assert(mtu and mtu == math.floor(mtu) and mtu >= 1280 and mtu <= 1500, 'Invalid XFRM MTU')
    local bypass, seen = {}, {}
    for _, prefix in ipairs(private) do
        bypass[#bypass + 1] = prefix
        seen[prefix] = true
    end
    local direct_ipv4 = p.direct_ipv4 or {}
    if type(direct_ipv4) == 'string' then direct_ipv4 = {direct_ipv4} end
    for _, address in ipairs(direct_ipv4) do
        local prefix = direct_prefix(address)
        if not seen[prefix] then
            bypass[#bypass + 1] = prefix
            seen[prefix] = true
        end
    end
    return {
        enabled = p.enabled == '1' or p.enabled == true,
        mode = p.mode,
        lan = lans[1],
        lans = lans,
        ifid = ifid,
        mtu = mtu,
        bypass = bypass,
        active = (p.enabled == '1' or p.enabled == true) and p.mode ~= 'direct'
    }
end

local function checked_secret(label, value)
    assert(not tostring(value or ''):find('[%z\r\n"]'), 'Invalid ' .. label)
    return value or ''
end

function M.credential_set(spec)
    assert(host(spec.server), 'Invalid server')
    local auth = spec.auth or 'eap'
    assert(auth == 'eap' or auth == 'psk', 'Unsupported auth')
    local remote_id = nonempty(spec.remote_id) and spec.remote_id or spec.server
    assert(host(remote_id) or nonempty(remote_id), 'Invalid remote ID')
    local local_id = spec.local_id or ''
    local username = checked_secret('username', spec.username)
    local password = checked_secret('password', spec.password)
    local psk = checked_secret('PSK', spec.psk)
    if auth == 'eap' then
        assert(nonempty(username), 'Missing EAP username')
        assert(nonempty(password), 'Missing EAP password')
        -- NordVPN: leave Local ID empty; do not default to username
    else
        assert(nonempty(psk), 'Missing PSK')
        if local_id == '' then local_id = '%any' end
    end
    return {
        server = spec.server,
        remote_id = remote_id,
        local_id = local_id,
        auth = auth,
        username = username,
        password = password,
        psk = psk
    }
end

function M.credentials(p)
    return M.credential_set({
        server = p.server,
        remote_id = p.remote_id,
        auth = p.auth,
        username = p.username,
        password = p.password,
        psk = p.psk,
        local_id = p.local_id
    })
end

local function add_backup_peer(peers, primary, name, server, remote_id, auth_opt, username_opt, password_opt, psk_opt, local_id_opt)
    if type(server) ~= 'string' or server == '' then return end
    assert(host(server), 'Invalid backup server')
    for _, peer in ipairs(peers) do
        assert(server ~= peer.server, 'Backup server must differ from other servers')
    end
    local auth = nonempty(auth_opt) and auth_opt or primary.auth
    local username, password, psk = primary.username, primary.password, primary.psk
    if auth == 'eap' and (nonempty(username_opt) or nonempty(password_opt) or auth ~= primary.auth) then
        username, password = username_opt, password_opt
    elseif auth == 'psk' and (nonempty(psk_opt) or auth ~= primary.auth) then
        psk = psk_opt
    end
    local backup_cred = M.credential_set({
        server = server,
        remote_id = remote_id,
        auth = auth,
        username = username,
        password = password,
        psk = psk,
        local_id = local_id_opt
    })
    peers[#peers + 1] = {
        name = name,
        server = backup_cred.server,
        remote_id = backup_cred.remote_id,
        cred = backup_cred
    }
end

function M.peers(p)
    local cred = M.credentials(p)
    local peers = {{name = 'mango', server = cred.server, remote_id = cred.remote_id, cred = cred}}
    add_backup_peer(peers, cred, 'mango2', p.server2, p.remote_id2, p.auth2, p.username2, p.password2, p.psk2, p.local_id2)
    add_backup_peer(peers, cred, 'mango3', p.server3, p.remote_id3, p.auth3, p.username3, p.password3, p.psk3, p.local_id3)
    return peers
end
function M.swanctl(p)
    local q = M.policy(p)
    local peers = M.peers(p)
    local remote_ports = {mango = p.remote_port, mango2 = p.remote_port2, mango3 = p.remote_port3}
    local lines = {'connections {'}
    for _, peer in ipairs(peers) do
        lines[#lines + 1] = '  ' .. peer.name .. ' {'
        lines[#lines + 1] = '    version = 2'
        if nonempty(p.local_addrs) then
            assert(M.ip4(p.local_addrs) and not p.local_addrs:find('/', 1, true), 'Invalid WAN IPv4')
            lines[#lines + 1] = '    local_addrs = ' .. p.local_addrs
        end
        lines[#lines + 1] = '    mobike = no'
        lines[#lines + 1] = '    remote_addrs = ' .. escape(peer.server)
        local remote_port = remote_ports[peer.name]
        if remote_port ~= nil and remote_port ~= '' then
            local raw = tostring(remote_port)
            local port = tonumber(raw)
            assert(raw:match('^%d+$') and port and port >= 1 and port <= 65535, 'Invalid remote UDP port')
            if port ~= 500 then
                -- Use the NAT-T socket from the start to keep the configured remote port.
                lines[#lines + 1] = '    local_port = 4500'
            end
            lines[#lines + 1] = '    remote_port = ' .. tostring(port)
        end
        lines[#lines + 1] = '    vips = 0.0.0.0'
        lines[#lines + 1] = '    keyingtries = 1'
        lines[#lines + 1] = '    dpd_delay = 30s'
        lines[#lines + 1] = '    dpd_timeout = 30s'
        local cred = peer.cred
        lines[#lines + 1] = '    encap = yes'
        lines[#lines + 1] = '    proposals = aes128-sha256-curve25519,aes256-sha256-modp2048,default'
        lines[#lines + 1] = '    local {'
        if nonempty(cred.local_id) then
            lines[#lines + 1] = '      id = "' .. escape(cred.local_id) .. '"'
        end
        if cred.auth == 'eap' then
            lines[#lines + 1] = '      auth = eap-mschapv2'
            lines[#lines + 1] = '      eap_id = "' .. escape(cred.username) .. '"'
        else
            lines[#lines + 1] = '      auth = psk'
        end
        lines[#lines + 1] = '    }'
        lines[#lines + 1] = '    remote {'
        lines[#lines + 1] = '      id = "' .. escape(peer.remote_id) .. '"'
        if cred.auth == 'eap' then
            lines[#lines + 1] = '      auth = pubkey'
        else
            lines[#lines + 1] = '      auth = psk'
        end
        lines[#lines + 1] = '    }'
        lines[#lines + 1] = '    children {'
        lines[#lines + 1] = '      ' .. peer.name .. ' {'
        lines[#lines + 1] = '        local_ts = 0.0.0.0/0'
        lines[#lines + 1] = '        remote_ts = 0.0.0.0/0'
        -- The watcher counts failures and switches servers. Charon must not redial by itself.
        lines[#lines + 1] = '        start_action = none'
        lines[#lines + 1] = '        close_action = none'
        lines[#lines + 1] = '        dpd_action = clear'
        lines[#lines + 1] = '        if_id_in = ' .. tostring(q.ifid)
        lines[#lines + 1] = '        if_id_out = ' .. tostring(q.ifid)
        -- Prefer ChaCha20-Poly1305 (software AEAD on MT7628). Keep the
        -- existing AES-CBC/SHA1 proposals so current peers still match.
        -- AEAD and classic algorithms must stay in separate proposals.
        lines[#lines + 1] = '        esp_proposals = chacha20poly1305,aes128-sha1,aes256-sha1'
        lines[#lines + 1] = '      }'
        lines[#lines + 1] = '    }'
        lines[#lines + 1] = '  }'
    end
    lines[#lines + 1] = '}'
    lines[#lines + 1] = 'secrets {'
    local seen = {}
    for _, peer in ipairs(peers) do
        local cred = peer.cred
        if cred.auth == 'eap' then
            local previous = seen['eap:' .. cred.username]
            if previous == nil then
                seen['eap:' .. cred.username] = cred.password
                lines[#lines + 1] = '  eap-' .. peer.name .. ' {'
                lines[#lines + 1] = '    id = "' .. escape(cred.username) .. '"'
                lines[#lines + 1] = '    secret = "' .. escape(cred.password) .. '"'
                lines[#lines + 1] = '  }'
            else
                assert(previous == cred.password, 'Same EAP username needs the same password')
            end
        else
            local previous = seen['psk:' .. cred.local_id]
            if previous == nil then
                seen['psk:' .. cred.local_id] = cred.psk
                lines[#lines + 1] = '  ike-' .. peer.name .. ' {'
                lines[#lines + 1] = '    id = "' .. escape(cred.local_id) .. '"'
                lines[#lines + 1] = '    secret = "' .. escape(cred.psk) .. '"'
                lines[#lines + 1] = '  }'
            else
                assert(previous == cred.psk, 'Same local ID needs the same PSK')
            end
        end
    end
    lines[#lines + 1] = '}'
    return table.concat(lines, '\n') .. '\n'
end

-- GFWList text -> +domain / -domain lines. Rejects wildcards, paths and regex.
function M.convert_gfwlist(text)
    assert(type(text) == 'string' and #text <= 512 * 1024 and text:find('[AutoProxy', 1, true), 'Invalid GFWList')
    local proxy, direct, skipped = {}, {}, 0
    for line in text:gmatch('[^\r\n]+') do
        line = line:match('^%s*(.-)%s*$')
        if line ~= '' and line:sub(1, 1) ~= '!' and line:sub(1, 1) ~= '[' then
            local except = line:sub(1, 2) == '@@'
            if except then line = line:sub(3) end
            line = line:gsub('^||', ''):gsub('^|', ''):gsub('^https?://', ''):gsub('^%.', '')
            line = line:gsub('[%^|]$', ''):gsub('/$', ''):lower()
            if M.domain(line) then
                if except then direct[line] = true else proxy[line] = true end
            else
                skipped = skipped + 1
            end
        end
    end
    local output, count = {}, 0
    for domain in pairs(direct) do output[#output + 1] = '-' .. domain end
    for domain in pairs(proxy) do
        if not direct[domain] then
            output[#output + 1] = '+' .. domain
            count = count + 1
        end
    end
    assert(count >= 100 and count <= 20000, 'Unexpected GFW domain count')
    table.sort(output)
    return table.concat(output, '\n') .. '\n', count, skipped
end

function M.dnsmasq(p)
    local q = M.policy(p)
    if not q.active then return '' end
    local lines = {'no-resolv', 'filter-AAAA'}
    local function add(s) lines[#lines + 1] = s end
    if q.mode == 'gfw' then
        for _, address in ipairs(M.domestic_dns) do add('server=' .. address) end
        local seen = {}
        for _, line in ipairs(p.gfw_domains or {}) do
            local flag, name = line:match('^([+-])([a-z0-9%.%-]+)$')
            if name and not seen[name] and M.domain(name) then
                seen[name] = true
                if flag == '+' then
                    for _, address in ipairs(M.tunnel_dns) do
                        add('server=/' .. name .. '/' .. address)
                    end
                    add('nftset=/' .. name .. '/4#inet#mango_ikev2#gfw4')
                else
                    for _, address in ipairs(M.domestic_dns) do
                        add('server=/' .. name .. '/' .. address)
                    end
                end
            end
        end
    elseif q.mode == 'split' then
        -- Domestic default so CN sites resolve nearby; GFW domains still use tunnel DNS.
        for _, address in ipairs(M.domestic_dns) do add('server=' .. address) end
        local seen = {}
        for _, line in ipairs(p.gfw_domains or {}) do
            local flag, name = line:match('^([+-])([a-z0-9%.%-]+)$')
            if flag == '+' and name and not seen[name] and M.domain(name) then
                seen[name] = true
                for _, address in ipairs(M.tunnel_dns) do
                    add('server=/' .. name .. '/' .. address)
                end
            end
        end
    else
        -- global: keep tunnel DNS only so a poisoned answer cannot win.
        for _, address in ipairs(M.tunnel_dns) do add('server=' .. address) end
    end
    return table.concat(lines, '\n') .. '\n'
end

function M.nft(p)
    local q = M.policy(p)
    local cn = {}
    if q.mode == 'split' then
        for _, cidr in ipairs(p.cn_cidrs or {}) do
            if cidr ~= '0.0.0.0/0' and M.ip4(cidr) then
                cn[#cn + 1] = cidr
            end
        end
    end
    local lines = {
        'add table inet mango_ikev2',
        'flush table inet mango_ikev2',
        'table inet mango_ikev2 {',
        'set bypass4 { type ipv4_addr; flags interval; auto-merge; elements = { ' ..
            table.concat(q.bypass, ', ') .. ' } }'
    }
    local function add(s) lines[#lines + 1] = s end
    if #cn > 0 then
        add('set cn4 { type ipv4_addr; flags interval; auto-merge; elements = { ' ..
            table.concat(cn, ', ') .. ' } }')
    end
    if q.mode == 'gfw' and q.active then
        -- Filled by dnsmasq nftset after a GFW domain resolves through the tunnel.
        add('set gfw4 { type ipv4_addr; flags timeout; timeout 2h; }')
    end
    local lan_set = nft_ifset(q.lans or {q.lan})
    add('chain guard { type filter hook forward priority -10; policy accept;')
    if q.active then
        -- fw4 zones do not cover xfrm-mango; accept tunnel forward before fail-closed.
        add('iifname ' .. lan_set .. ' oifname "xfrm-mango" accept')
        add('iifname "xfrm-mango" oifname ' .. lan_set .. ' accept')
    end
    if q.active and q.mode ~= 'gfw' then
        add('iifname ' .. lan_set .. ' jump fail_closed')
    end
    add('}')
    add('chain fail_closed {')
    add('ip daddr @bypass4 return')
    if #cn > 0 then add('ip daddr @cn4 return') end
    add('oifname "xfrm-mango" return')
    add('ip6 daddr { fc00::/7, fe80::/10, ff00::/8 } return')
    -- split/global: public destinations outside the tunnel must not leak.
    add('drop\n}')
    if q.active then
        add('chain capture {')
        add('fib daddr type local return')
        add('ip daddr @bypass4 return')
        if #cn > 0 then add('ip daddr @cn4 return') end
        if q.mode == 'gfw' then
            add('ip daddr @gfw4 meta mark set 0x101 accept')
        else
            add('meta nfproto ipv4 meta mark set 0x101 accept')
        end
        add('}')
        add('chain prerouting { type filter hook prerouting priority -160; policy accept;')
        add('ct direction reply return')
        -- Port 53 is hijacked to local dnsmasq and must not enter the tunnel itself.
        add('meta l4proto { tcp, udp } th dport 53 return')
        add('iifname ' .. lan_set .. ' jump capture')
        add('}')
        add('chain dns_capture { type nat hook prerouting priority -105; policy accept;')
        add('iifname ' .. lan_set .. ' meta nfproto ipv4 meta l4proto { tcp, udp } th dport 53 redirect to :53')
        add('}')
        add('chain postrouting { type nat hook postrouting priority srcnat; policy accept;')
        add('oifname "xfrm-mango" masquerade')
        add('}')
    end
    add('}')
    return table.concat(lines, '\n') .. '\n'
end

return M
