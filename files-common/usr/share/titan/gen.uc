#!/usr/bin/ucode
// Titan config generator.
//
// Builds the xray config from three inputs:
//   - the cached subscription body (share links, base64 or Xray JSON)
//   - the routing policy (policy.json)
//   - downloaded domain lists
// and writes config.json.new plus helper files into the output dir.
// It never starts anything: the caller validates with `xray run -test`
// and swaps the file in only when the test passes.
//
// Usage: ucode gen.uc [sub] [policy] [listsdir] [outdir] [keep_filter] [unpaid_marker] [previous_nodes]

import { readfile, writefile, lsdir, stat } from 'fs';

const SUB      = ARGV[0] || '/etc/titan/sub.raw';
const POLICY   = ARGV[1] || '/etc/titan/policy.json';
const LISTS    = ARGV[2] || '/etc/titan/lists';
const OUT      = ARGV[3] || '/var/etc/titan';
const KEEP     = ARGV[4] || '';
const UNPAID   = ARGV[5] || 'Router_Telegram';

const MARK_XRAY   = 8192;          // 0x2000, skipped by the nft rules
const TPROXY_PORT = 12345;
// Per-device modes (see "titan device"): nft sends such devices to their
// own inbound, so a change of mode never needs a new config.
const TPROXY_VPN    = 12346;          // YouTube and Discord through VPN
const TPROXY_DIRECT = 12347;          // no VPN at all
const DNS_PORT    = 5300;
const API_ADDR    = '127.0.0.1:10085';
const METRICS     = '127.0.0.1:10086';
const FAKE_POOL   = '198.18.0.0/15';
// Upstreams for everything that is not FakeDNS, in order. Plain Yandex
// first: these names go direct anyway, and blocked ones are FakeDNS.
// DoH by IP used to lead, but where the provider passes only Russian
// addresses (mobile-style white lists, partial outages) every new name
// then waited seconds for it to time out. The provider's own resolver
// (through dnsmasq) next, DoH last.
const DNS_PLAIN   = '77.88.8.8';
const DNS_DOH     = 'https://8.8.8.8/dns-query';
const DNS_UP      = [ DNS_PLAIN, { address: '127.0.0.1', port: 53 }, DNS_DOH, 'https://1.1.1.1/dns-query' ];

function fail(msg) {
	warn('gen: ' + msg + '\n');
	exit(1);
}

function load_json(path) {
	let s = readfile(path);
	if (s == null)
		return null;
	try {
		return json(s);
	}
	catch (e) {
		return null;
	}
}

function urldecode(s) {
	if (s == null)
		return '';
	return replace(s, /%([0-9A-Fa-f][0-9A-Fa-f])/g, (m, h) => chr(hex(h)));
}

function b64(s) {
	s = replace(trim(s), /[\r\n\t ]/g, '');
	s = replace(s, /-/g, '+');
	s = replace(s, /_/g, '/');
	while (length(s) % 4)
		s += '=';
	return b64dec(s);
}

function parse_query(q) {
	let r = {};
	if (!q)
		return r;
	for (let kv in split(q, '&')) {
		if (kv == '')
			continue;
		let i = index(kv, '=');
		if (i < 0)
			r[lc(kv)] = '';
		else
			r[lc(substr(kv, 0, i))] = urldecode(substr(kv, i + 1));
	}
	return r;
}

// "user@host:port" -> { user, host, port }, IPv6 hosts in brackets.
function split_authority(a) {
	let user = null;
	let at = index(a, '@');
	if (at >= 0) {
		// The last '@' separates credentials: passwords may contain '@'.
		let last = at;
		while (true) {
			let n = index(substr(a, last + 1), '@');
			if (n < 0)
				break;
			last = last + 1 + n;
		}
		user = urldecode(substr(a, 0, last));
		a = substr(a, last + 1);
	}
	let host, port;
	let m = match(a, /^\[([^\]]+)\]:([0-9]+)$/);
	if (m) {
		host = m[1]; port = m[2];
	}
	else {
		m = match(a, /^([^:]+):([0-9]+)$/);
		if (!m)
			return null;
		host = m[1]; port = m[2];
	}
	return { user, host, port: int(port) };
}

// Split "scheme://rest#name" into parts.
function split_uri(uri) {
	let name = '';
	let h = index(uri, '#');
	if (h >= 0) {
		name = urldecode(substr(uri, h + 1));
		uri = substr(uri, 0, h);
	}
	let m = match(uri, /^([a-z0-9]+):\/\/(.*)$/);
	if (!m)
		return null;
	let rest = m[2], query = '';
	let q = index(rest, '?');
	if (q >= 0) {
		query = substr(rest, q + 1);
		rest = substr(rest, 0, q);
	}
	// "host:port/" — some generators add a trailing slash
	rest = replace(rest, /\/+$/, '');
	return { scheme: m[1], rest, query: parse_query(query), name: trim(name) };
}

function stream_settings(p, default_security) {
	let net = lc(p.type || p.net || 'tcp');
	if (net == 'splithttp')
		net = 'xhttp';
	let sec = lc(p.security || default_security || 'none');
	let ss = { network: net, security: sec };

	if (sec == 'reality') {
		ss.realitySettings = {
			serverName: p.sni || p.peer || '',
			fingerprint: p.fp || 'chrome',
			publicKey: p.pbk || '',
			shortId: p.sid || '',
			spiderX: p.spx || ''
		};
		if (p.pqv)
			ss.realitySettings.mldsa65Verify = p.pqv;
		if (!ss.realitySettings.publicKey)
			return null;
	}
	else if (sec == 'tls') {
		ss.tlsSettings = { serverName: p.sni || p.peer || p.host || '' };
		if (p.fp)
			ss.tlsSettings.fingerprint = p.fp;
		if (p.alpn)
			ss.tlsSettings.alpn = split(p.alpn, ',');
	}
	else if (sec != 'none' && sec != '') {
		return null;
	}

	if (net == 'ws') {
		ss.wsSettings = { path: p.path || '/' };
		if (p.host)
			ss.wsSettings.host = p.host;
	}
	else if (net == 'grpc') {
		ss.grpcSettings = { serviceName: p.servicename || p.path || '' };
		if (p.authority)
			ss.grpcSettings.authority = p.authority;
		if (p.mode == 'multi')
			ss.grpcSettings.multiMode = true;
	}
	else if (net == 'httpupgrade') {
		ss.httpupgradeSettings = { path: p.path || '/' };
		if (p.host)
			ss.httpupgradeSettings.host = p.host;
	}
	else if (net == 'xhttp') {
		ss.xhttpSettings = { path: p.path || '/', mode: p.mode || 'auto' };
		if (p.host)
			ss.xhttpSettings.host = p.host;
		if (p.extra) {
			try {
				ss.xhttpSettings.extra = json(p.extra);
			}
			catch (e) {
				return null;
			}
		}
	}
	else if (net == 'tcp' || net == 'raw') {
		ss.network = 'raw';
		if (lc(p.headertype || '') == 'http') {
			ss.rawSettings = {
				header: {
					type: 'http',
					request: {
						path: [ p.path || '/' ],
						headers: { Host: [ p.host || '' ] }
					}
				}
			};
		}
	}
	else if (net == 'kcp' || net == 'mkcp') {
		ss.network = 'kcp';
		ss.kcpSettings = {};
		if (p.seed)
			ss.kcpSettings.seed = p.seed;
		if (p.headertype)
			ss.kcpSettings.header = { type: p.headertype };
	}
	else {
		// h2/http and quic transports are gone from current xray.
		return null;
	}
	return ss;
}

function parse_vless(u) {
	let a = split_authority(u.rest);
	if (!a || !a.user)
		return null;
	let p = u.query;
	let ss = stream_settings(p, 'none');
	if (!ss)
		return null;
	let user = { id: a.user, encryption: p.encryption || 'none' };
	if (p.flow)
		user.flow = p.flow;
	return {
		name: u.name, address: a.host, port: a.port,
		ob: {
			protocol: 'vless',
			settings: { vnext: [ { address: a.host, port: a.port, users: [ user ] } ] },
			streamSettings: ss
		}
	};
}

function parse_trojan(u) {
	let a = split_authority(u.rest);
	if (!a || !a.user)
		return null;
	let ss = stream_settings(u.query, 'tls');
	if (!ss)
		return null;
	return {
		name: u.name, address: a.host, port: a.port,
		ob: {
			protocol: 'trojan',
			settings: { servers: [ { address: a.host, port: a.port, password: a.user } ] },
			streamSettings: ss
		}
	};
}

function parse_ss(u) {
	let rest = u.rest, method, password, a;
	if (index(rest, '@') >= 0) {
		a = split_authority(rest);
		if (!a)
			return null;
		let cred = a.user;
		if (index(cred, ':') < 0)
			cred = b64(cred);
		if (!cred || index(cred, ':') < 0)
			return null;
		let i = index(cred, ':');
		method = substr(cred, 0, i);
		password = substr(cred, i + 1);
	}
	else {
		let dec = b64(rest);
		if (!dec)
			return null;
		a = split_authority(dec);
		if (!a || !a.user)
			return null;
		let i = index(a.user, ':');
		if (i < 0)
			return null;
		method = substr(a.user, 0, i);
		password = substr(a.user, i + 1);
	}
	return {
		name: u.name, address: a.host, port: a.port,
		ob: {
			protocol: 'shadowsocks',
			settings: { servers: [ { address: a.host, port: a.port, method, password } ] }
		}
	};
}

function parse_vmess(uri) {
	let dec = b64(substr(uri, 8));
	if (!dec)
		return null;
	let v;
	try {
		v = json(dec);
	}
	catch (e) {
		return null;
	}
	if (type(v) != 'object' || !v.add || !v.id)
		return null;
	let p = {
		type: v.net || 'tcp', security: (v.tls == 'tls') ? 'tls' : 'none',
		sni: v.sni || '', host: v.host || '', path: v.path || '',
		headertype: v.type || '', fp: v.fp || '', alpn: v.alpn || ''
	};
	let ss = stream_settings(p, 'none');
	if (!ss)
		return null;
	return {
		name: v.ps || '', address: v.add, port: int(v.port),
		ob: {
			protocol: 'vmess',
			settings: { vnext: [ { address: v.add, port: int(v.port), users: [ { id: v.id, security: v.scy || 'auto' } ] } ] },
			streamSettings: ss
		}
	};
}

function parse_link(line) {
	if (substr(line, 0, 8) == 'vmess://')
		return parse_vmess(line);
	let u = split_uri(line);
	if (!u)
		return null;
	if (u.scheme == 'vless')
		return parse_vless(u);
	if (u.scheme == 'trojan')
		return parse_trojan(u);
	if (u.scheme == 'ss')
		return parse_ss(u);
	return null;
}

// Xray JSON subscription: an array of full configs or one config.
function nodes_from_json(doc) {
	let out = [];
	let configs = (type(doc) == 'array') ? doc : [ doc ];
	for (let c in configs) {
		if (type(c) != 'object' || type(c.outbounds) != 'array')
			continue;
		for (let ob in c.outbounds) {
			if (type(ob) != 'object')
				continue;
			let proto = ob.protocol;
			if (!(proto in [ 'vless', 'vmess', 'trojan', 'shadowsocks' ]))
				continue;
			let s = ob.settings || {};
			let srv = (s.vnext && s.vnext[0]) || (s.servers && s.servers[0]) || s;
			if (!srv.address)
				continue;
			let copy = { protocol: proto, settings: s };
			if (ob.streamSettings)
				copy.streamSettings = ob.streamSettings;
			if (ob.mux)
				copy.mux = ob.mux;
			push(out, {
				name: c.remarks || ob.tag || '',
				address: srv.address, port: int(srv.port), ob: copy
			});
		}
	}
	return out;
}

function nodes_from_body(body) {
	let t = trim(body);
	if (t == '')
		return [];
	let first = substr(t, 0, 1);
	if (first == '[' || first == '{') {
		try {
			return nodes_from_json(json(t));
		}
		catch (e) {
			return [];
		}
	}
	let text = t;
	if (index(t, '://') < 0) {
		let dec = b64(t);
		if (dec == null)
			return [];
		text = dec;
	}
	let out = [];
	for (let line in split(text, '\n')) {
		line = trim(line);
		if (line == '' || substr(line, 0, 1) == '#')
			continue;
		let n = parse_link(line);
		if (n)
			push(out, n);
	}
	return out;
}

// Addresses Remnawave and friends use for "subscription expired" stubs.
function is_stub(addr) {
	return addr in [ '0.0.0.0', '127.0.0.1', '1.1.1.1', 'localhost', '' ];
}

// ── domain lists ─────────────────────────────────────────────────

// Normalise one list line to xray syntax. Plain lines become
// "domain:" — in xray a bare string is a substring match.
function norm_domain(line) {
	line = trim(line);
	if (line == '' || substr(line, 0, 1) == '#')
		return null;
	line = replace(line, /:@[A-Za-z0-9!_-]+$/, '');
	let m = match(line, /^(domain|full|keyword|regexp):(.+)$/);
	if (m)
		return m[1] + ':' + lc(m[2]);
	if (match(line, /^[A-Za-z0-9._-]+$/) && index(line, '.') >= 0)
		return 'domain:' + lc(replace(line, /^\.+/, ''));
	return null;
}

function add_lines(set, text) {
	if (text == null)
		return 0;
	let n = 0;
	for (let l in split(text, '\n')) {
		let d = norm_domain(l);
		if (d && !set[d]) {
			set[d] = true;
			n++;
		}
	}
	return n;
}

function add_array(set, arr) {
	for (let l in (arr || [])) {
		let d = norm_domain(l);
		if (d)
			set[d] = true;
	}
}

// nfqws hostlist: subdomains match by default, '^' pins an exact host.
function hostlist(set) {
	let out = [];
	for (let d in keys(set)) {
		let m = match(d, /^(domain|full):(.+)$/);
		if (!m)
			continue;
		push(out, (m[1] == 'full') ? '^' + m[2] : m[2]);
	}
	return join('\n', sort(out)) + '\n';
}

// ── main ─────────────────────────────────────────────────────────

let policy = load_json(POLICY) || load_json('/usr/share/titan/policy.json');
if (type(policy) != 'object')
	fail('no usable policy');

let body = readfile(SUB);
if (body == null)
	fail('no subscription cache at ' + SUB);

let raw_nodes = nodes_from_body(body);
let nodes = [], unpaid = false, skipped = 0, stubs = 0, seen = {};
for (let n in raw_nodes) {
	if (UNPAID != '' && index(n.name, UNPAID) >= 0) {
		unpaid = true;
		continue;
	}
	// Expired or disabled users get placeholder hosts on 0.0.0.0.
	if (is_stub(n.address) || !n.port) {
		stubs++;
		continue;
	}
	if (KEEP != '' && index(n.name, KEEP) < 0) {
		skipped++;
		continue;
	}
	// Remnawave can list the same host twice under one name.
	let key = sprintf('%s|%s|%d', n.name, n.address, n.port);
	if (seen[key])
		continue;
	seen[key] = true;
	push(nodes, n);
}

if (length(nodes) == 0) {
	if (stubs > 0)
		unpaid = true;
	writefile(OUT + '/gen.json', sprintf('%J\n', {
		ok: false, error: unpaid ? 'unpaid' : 'no_nodes',
		parsed: length(raw_nodes), skipped, stubs, unpaid
	}));
	fail(unpaid ? 'subscription is not paid' : 'no usable nodes in the subscription');
}

// Tags are positional, so remap a manual choice when the subscription
// changes order. A missing or ambiguous identity must fall back to auto.
function node_identity(n) {
	return sprintf('%J', [ n.protocol, n.address, n.port, n.name == n.tag ? '' : n.name ]);
}

function server_map(previous, current) {
	let by_id = {}, result = {};
	for (let n in current) {
		let key = node_identity(n);
		by_id[key] = by_id[key] ? 'auto' : n.tag;
	}
	if (type(previous) == 'array') {
		for (let n in previous)
			result[n.tag] = by_id[node_identity(n)] || 'auto';
	}
	return result;
}

let outbounds = [], node_info = [];
for (let i = 0; i < length(nodes); i++) {
	let n = nodes[i];
	let tag = sprintf('p-%d', i + 1);
	let ob = n.ob;
	ob.tag = tag;
	ob.streamSettings = ob.streamSettings || {};
	ob.streamSettings.sockopt = ob.streamSettings.sockopt || {};
	ob.streamSettings.sockopt.mark = MARK_XRAY;
	delete ob.streamSettings.sockopt.dialerProxy;
	push(outbounds, ob);
	push(node_info, { tag, name: n.name || tag, address: n.address, port: n.port, protocol: ob.protocol });
}

push(outbounds,
	{ tag: 'direct', protocol: 'freedom', settings: { domainStrategy: 'UseIPv4' },
	  streamSettings: { sockopt: { mark: MARK_XRAY } } },
	{ tag: 'block', protocol: 'blackhole' },
	{ tag: 'dns-out', protocol: 'dns',
	  // HTTPS records (65) get an empty answer: they can carry real
	  // address hints that would bypass FakeDNS. A/AAAA are ours, any
	  // other type goes upstream untouched.
	  settings: { rules: [
		{ action: 'return', qType: 65, rCode: 0 },
		{ action: 'hijack', qType: '1,28' },
		{ action: 'direct' }
	  ] },
	  streamSettings: { sockopt: { mark: MARK_XRAY } } }
);

// Domain sets. Everything in "fake" is answered by FakeDNS, which is
// what makes it reach xray at all; the routing below only decides
// which outbound it leaves through.
let fake = {}, counts = {};
for (let l in (policy.domain_lists || []))
	counts[l.name] = add_lines(fake, readfile(LISTS + '/' + l.name + '.txt'));
add_array(fake, policy.proxy_domains);

let services = policy.services || {};
let svc_sets = {};
for (let name in [ 'youtube', 'discord' ]) {
	let s = services[name] || {};
	let set = {};
	add_lines(set, readfile(LISTS + '/svc-' + name + '.txt'));
	add_array(set, s.domains);
	svc_sets[name] = set;
	for (let d in keys(set))
		fake[d] = true;
}

let direct = {};
add_array(direct, policy.direct_domains);
let direct_list = sort(keys(direct));

let dns_servers = [
	{ address: '127.0.0.1', port: 53, domains: [ 'domain:lan' ], skipFallback: true }
];
if (length(direct_list))
	// Our own hosts: DoH, which the provider cannot NXDOMAIN, with the
	// plain servers below as fallback. skipFallback keeps this DoH out of
	// the fallback chain for every other name: there it would come first
	// and make each new name wait for it wherever DoH is cut off.
	push(dns_servers, { address: DNS_DOH, domains: direct_list, skipFallback: true });
push(dns_servers, { address: 'fakedns', domains: sort(keys(fake)), skipFallback: true });
for (let a in DNS_UP)
	push(dns_servers, a);

let rules = [
	{ inboundTag: [ 'dns-in' ], outboundTag: 'dns-out' },
	{ inboundTag: [ 'dns-internal' ], outboundTag: 'direct' },
	{ inboundTag: [ 'tproxy-direct' ], outboundTag: 'direct' },
	{ ip: [ '10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16', '127.0.0.0/8', '169.254.0.0/16' ],
	  outboundTag: 'direct' }
];
if (policy.block_quic !== false)
	push(rules, { network: 'udp', port: '443', outboundTag: 'block' });
push(rules, { protocol: [ 'bittorrent' ], outboundTag: 'direct' });
if (length(direct_list))
	push(rules, { domain: direct_list, outboundTag: 'direct' });
let svc_all = sort(keys(svc_sets.youtube));
for (let d in sort(keys(svc_sets.discord)))
	push(svc_all, d);
push(rules,
	{ inboundTag: [ 'tproxy-vpn' ], domain: svc_all, balancerTag: 'vpn' },
	{ ruleTag: 'yt', domain: sort(keys(svc_sets.youtube)), balancerTag: 'yt' },
	{ ruleTag: 'dc', domain: sort(keys(svc_sets.discord)), balancerTag: 'dc' },
	{ network: 'tcp,udp', balancerTag: 'auto' }
);

let tproxy_in = (tag, port) => ({
	tag, listen: '0.0.0.0', port, protocol: 'dokodemo-door',
	settings: { network: 'tcp,udp', followRedirect: true },
	streamSettings: { sockopt: { tproxy: 'tproxy' } },
	sniffing: { enabled: true, destOverride: [ 'fakedns', 'http', 'tls', 'quic' ], routeOnly: false }
});

// With every node down, blocked sites in 'auto' go direct: the client
// gets what any router would give him (what the provider does not block
// opens, the rest fails fast) instead of a connection hanging on a dead
// node.
// YouTube and Discord ('yt', 'dc', and 'vpn' for devices kept in VPN)
// stay on the nodes: without a paid subscription they must not work.
let balancer = (tag, fallback) => ({
	tag, selector: [ 'p-' ], strategy: { type: 'leastPing' }, fallbackTag: fallback ?? 'p-1'
});

let cfg = {
	log: { loglevel: 'warning', access: 'none' },
	api: { tag: 'api', listen: API_ADDR, services: [ 'RoutingService' ] },
	metrics: { tag: 'metrics', listen: METRICS },
	stats: {},
	policy: { system: { statsOutboundUplink: true, statsOutboundDownlink: true } },
	dns: { tag: 'dns-internal', queryStrategy: 'UseIPv4', servers: dns_servers },
	fakedns: [ { ipPool: FAKE_POOL, poolSize: 65535 } ],
	inbounds: [
		tproxy_in('tproxy', TPROXY_PORT),
		tproxy_in('tproxy-vpn', TPROXY_VPN),
		tproxy_in('tproxy-direct', TPROXY_DIRECT),
		{
			tag: 'dns-in', listen: '0.0.0.0', port: DNS_PORT, protocol: 'dokodemo-door',
			settings: { address: DNS_PLAIN, port: 53, network: 'tcp,udp' }
		}
	],
	outbounds,
	routing: {
		domainStrategy: 'AsIs',
		rules,
		balancers: [ balancer('auto', 'direct'), balancer('yt'), balancer('dc'), balancer('vpn') ]
	},
	observatory: {
		subjectSelector: [ 'p-' ],
		probeURL: 'https://www.gstatic.com/generate_204',
		probeInterval: '1m',
		enableConcurrency: true
	}
};

writefile(OUT + '/config.json.new', sprintf('%J\n', cfg));
writefile(OUT + '/nodes.json.new', sprintf('%J\n', node_info));
writefile(OUT + '/youtube.hosts.new', hostlist(svc_sets.youtube));
writefile(OUT + '/discord.hosts.new', hostlist(svc_sets.discord));
writefile(OUT + '/gen.json', sprintf('%J\n', {
	ok: true, nodes: length(nodes), parsed: length(raw_nodes), skipped, stubs, unpaid,
	server_map: server_map(ARGV[6] ? load_json(ARGV[6]) : null, node_info),
	fake_domains: length(keys(fake)), lists: counts
}));
print(sprintf('nodes=%d fake_domains=%d\n', length(nodes), length(keys(fake))));
