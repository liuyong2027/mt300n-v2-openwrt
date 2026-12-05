local model = dofile('package/luci-app-mango-ikev2/root/usr/lib/mango-ikev2/model.lua')
local settings = { enabled = '1', mode = 'split', cn_cidrs = {'198.51.100.0/24'} }
local defaults = model.policy(settings).bypass
assert(#defaults == 8)
settings.direct_ipv4 = {}
assert(table.concat(model.policy(settings).bypass, ',') == table.concat(defaults, ','))

local host = '192.0.2.42/32'
local network = '203.0.113.96/27'
settings.direct_ipv4 = {
    '192.0.2.42', host, '203.000.113.99/27', '192.168.0.0/16'
}
local bypass = model.policy(settings).bypass
assert(#bypass == #defaults + 2 and bypass[9] == host and bypass[10] == network)
for _, mode in ipairs({'split', 'gfw', 'global'}) do
    settings.mode = mode
    local rules = model.nft(settings)
    local set = assert(rules:match('set bypass4 [^\n]+'))
    assert(set:find(host, 1, true) and set:find(network, 1, true))
    assert(rules:match('chain fail_closed {[^}]+ip daddr @bypass4 return'))
    assert(rules:match('chain capture {[^}]+ip daddr @bypass4 return'))
end

settings.direct_ipv4 = '192.0.2.8'
assert(model.policy(settings).bypass[9] == '192.0.2.8/32')
for _, value in ipairs({'192.0.2.256', '192.0.2.42/33', '::1', 'test.example', '192.0.2.42/255.255.255.0'}) do
    settings.direct_ipv4 = {value}
    assert(not pcall(model.policy, settings), value)
end
