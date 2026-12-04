import Foundation
import WebKit

/// 环境伪装：网站被地区/风控拦住时（“尚未在你所在的地区推出”之类），让页面读到的本机环境变成目标地区的“标准结果”。
/// 伪装的是页面能用 JS 读到的东西：语言、时区、定位、请求语言头；IP 不变。
/// 验证码、支付、账号登录这些域名保持原样，免得被风控判成异常。
struct EnvProfile: Identifiable, Hashable {
    let id: String
    let name: String
    let lang: String
    let langs: [String]
    let tz: String
    let lat: Double
    let lon: Double
    var acceptLanguage: String { langs.enumerated().map { $0.offset == 0 ? $0.element : "\($0.element);q=\(String(format: "%.1f", 1 - Double($0.offset) * 0.1))" }.joined(separator: ",") }
}

enum EnvSpoof {
    static let profiles: [EnvProfile] = [
        .init(id: "US", name: "美国", lang: "en-US", langs: ["en-US", "en"], tz: "America/New_York", lat: 40.7128, lon: -74.0060),
        .init(id: "JP", name: "日本", lang: "ja-JP", langs: ["ja-JP", "ja", "en-US"], tz: "Asia/Tokyo", lat: 35.6762, lon: 139.6503),
        .init(id: "SG", name: "新加坡", lang: "en-SG", langs: ["en-SG", "en"], tz: "Asia/Singapore", lat: 1.3521, lon: 103.8198),
        .init(id: "TW", name: "台湾", lang: "zh-TW", langs: ["zh-TW", "zh", "en-US"], tz: "Asia/Taipei", lat: 25.0330, lon: 121.5654),
        .init(id: "HK", name: "香港", lang: "zh-HK", langs: ["zh-HK", "zh", "en-US"], tz: "Asia/Hong_Kong", lat: 22.3193, lon: 114.1694),
        .init(id: "KR", name: "韩国", lang: "ko-KR", langs: ["ko-KR", "ko", "en-US"], tz: "Asia/Seoul", lat: 37.5665, lon: 126.9780),
        .init(id: "GB", name: "英国", lang: "en-GB", langs: ["en-GB", "en"], tz: "Europe/London", lat: 51.5074, lon: -0.1278),
        .init(id: "DE", name: "德国", lang: "de-DE", langs: ["de-DE", "de", "en-US"], tz: "Europe/Berlin", lat: 52.5200, lon: 13.4050),
        .init(id: "FR", name: "法国", lang: "fr-FR", langs: ["fr-FR", "fr", "en-US"], tz: "Europe/Paris", lat: 48.8566, lon: 2.3522),
    ]

    static func profile(_ id: String) -> EnvProfile? { profiles.first { $0.id == id.uppercased() } }

    /// 这些域名必须看到真实环境
    static let untouched: [String] = [
        "challenges.cloudflare.com", "hcaptcha.com", "recaptcha.net", "geetest.com", "captcha-delivery.com", "datadome.co", "arkoselabs.com",
        "stripe.com", "stripe.network", "paypal.com", "adyen.com", "alipay.com", "unionpay.com",
        "accounts.google.com", "login.microsoftonline.com", "appleid.apple.com", "idmsa.apple.com",
    ]

    /// 站点键：去掉 www.
    static func siteKey(_ host: String?) -> String {
        var h = (host ?? "").lowercased()
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }

    /// 某个地址当前生效的伪装地区
    static func region(for url: URL?, prefs: BrowserPrefs) -> EnvProfile? {
        let h = siteKey(url?.host)
        if !h.isEmpty {
            for (k, v) in prefs.siteRegions where h == k || h.hasSuffix("." + k) { return profile(v) }
        }
        return prefs.region.isEmpty ? nil : profile(prefs.region)
    }

    static func userScript(prefs: BrowserPrefs) -> WKUserScript? {
        guard !prefs.region.isEmpty || !prefs.siteRegions.isEmpty else { return nil }
        var map: [String: Any] = [:]
        for p in profiles {
            map[p.id] = ["lang": p.lang, "langs": p.langs, "tz": p.tz, "lat": p.lat, "lon": p.lon, "al": p.acceptLanguage]
        }
        let cfg: [String: Any] = ["profiles": map, "sites": prefs.siteRegions, "global": prefs.region, "skip": untouched]
        guard let d = try? JSONSerialization.data(withJSONObject: cfg), let json = String(data: d, encoding: .utf8) else { return nil }
        return WKUserScript(source: js.replacingOccurrences(of: "__CFG__", with: json), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

    private static let js = #"""
    (function () { try {
      var CFG = __CFG__, host = location.hostname.toLowerCase().replace(/^www\./, '');
      for (var i = 0; i < CFG.skip.length; i++) { var s = CFG.skip[i]; if (host === s || host.endsWith('.' + s)) return; }
      var id = CFG.global;
      for (var k in CFG.sites) { if (host === k || host.endsWith('.' + k)) { id = CFG.sites[k]; break; } }
      var P = CFG.profiles[id]; if (!P) return;

      // 让被改过的函数看起来仍是原生函数
      var natives = new WeakMap(), fts = Function.prototype.toString;
      var ts = function toString() { var n = natives.get(this); return n !== undefined ? n : fts.call(this); };
      natives.set(ts, 'function toString() { [native code] }');
      Object.defineProperty(Function.prototype, 'toString', { value: ts, writable: true, configurable: true });
      function mark(f, name) { try { Object.defineProperty(f, 'name', { value: name, configurable: true }); } catch (e) {} natives.set(f, 'function ' + name + '() { [native code] }'); return f; }
      function wrap(obj, name, make) { var o = obj[name]; if (typeof o !== 'function') return; Object.defineProperty(obj, name, { value: mark(make(o), name), writable: true, configurable: true, enumerable: false }); }
      function getter(obj, name, val) { Object.defineProperty(obj, name, { get: mark(function () { return val; }, 'get ' + name), configurable: true, enumerable: true }); }

      // 语言
      var langs = Object.freeze(P.langs.slice());
      getter(Navigator.prototype, 'language', P.lang);
      getter(Navigator.prototype, 'languages', langs);

      // 时区：Intl 和 Date
      var ODTF = Intl.DateTimeFormat, ODate = Date, TZ = P.tz;
      function DTF(l, o) {
        o = Object.assign({}, o || {}); if (!o.timeZone) o.timeZone = TZ;
        return new ODTF(l === undefined ? P.lang : l, o);
      }
      DTF.prototype = ODTF.prototype; DTF.supportedLocalesOf = ODTF.supportedLocalesOf.bind(ODTF);
      mark(DTF, 'DateTimeFormat'); Object.defineProperty(Intl, 'DateTimeFormat', { value: DTF, writable: true, configurable: true });
      var ro = ODTF.prototype.resolvedOptions;
      wrap(ODTF.prototype, 'resolvedOptions', function (o) { return function resolvedOptions() { var r = o.apply(this, arguments); if (!this.__luno) { r.timeZone = TZ; } return r; }; });
      var fmt = new ODTF('en-US', { timeZone: TZ, hourCycle: 'h23', year: 'numeric', month: 'numeric', day: 'numeric', hour: 'numeric', minute: 'numeric', second: 'numeric' });
      var gt = ODate.prototype.getTime, gu = {};
      ['FullYear', 'Month', 'Date', 'Day', 'Hours', 'Minutes', 'Seconds'].forEach(function (n) { gu[n] = ODate.prototype['getUTC' + n]; });
      function eastMin(t) {
        var p = fmt.formatToParts(new ODate(t)), v = {};
        p.forEach(function (x) { v[x.type] = +x.value; });
        var local = ODate.UTC(v.year, v.month - 1, v.day, v.hour % 24, v.minute, v.second);
        return Math.round((local - Math.floor(t / 1000) * 1000) / 60000);
      }
      wrap(ODate.prototype, 'getTimezoneOffset', function () { return function getTimezoneOffset() { var t = gt.call(this); return isNaN(t) ? NaN : -eastMin(t); }; });
      ['FullYear', 'Month', 'Date', 'Day', 'Hours', 'Minutes', 'Seconds'].forEach(function (n) {
        wrap(ODate.prototype, 'get' + n, function () { return function () { var t = gt.call(this); if (isNaN(t)) return NaN; return gu[n].call(new ODate(t + eastMin(t) * 60000)); }; });
      });
      var DAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'], MON = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
      function z(n) { return (n < 10 ? '0' : '') + n; }
      function tzName(t) { try { return new ODTF('en-US', { timeZone: TZ, timeZoneName: 'long' }).formatToParts(new ODate(t)).filter(function (x) { return x.type === 'timeZoneName'; })[0].value; } catch (e) { return TZ; } }
      function parts(d) {
        var t = gt.call(d); if (isNaN(t)) return null;
        var e = eastMin(t), s = new ODate(t + e * 60000), a = Math.abs(e);
        return { t: t, y: gu.FullYear.call(s), m: gu.Month.call(s), d: gu.Date.call(s), w: gu.Day.call(s), h: gu.Hours.call(s), mi: gu.Minutes.call(s), s: gu.Seconds.call(s),
                 off: 'GMT' + (e < 0 ? '-' : '+') + z(Math.floor(a / 60)) + z(a % 60) };
      }
      function dateStr(p) { return DAYS[p.w] + ' ' + MON[p.m] + ' ' + z(p.d) + ' ' + p.y; }
      function timeStr(p, t) { return z(p.h) + ':' + z(p.mi) + ':' + z(p.s) + ' ' + p.off + ' (' + tzName(t) + ')'; }
      wrap(ODate.prototype, 'toString', function () { return function toString() { var p = parts(this); return p ? dateStr(p) + ' ' + timeStr(p, p.t) : 'Invalid Date'; }; });
      wrap(ODate.prototype, 'toDateString', function () { return function toDateString() { var p = parts(this); return p ? dateStr(p) : 'Invalid Date'; }; });
      wrap(ODate.prototype, 'toTimeString', function () { return function toTimeString() { var p = parts(this); return p ? timeStr(p, p.t) : 'Invalid Date'; }; });
      ['toLocaleString', 'toLocaleDateString', 'toLocaleTimeString'].forEach(function (n) {
        wrap(ODate.prototype, n, function (o) { return function () {
          var a = [].slice.call(arguments), opt = Object.assign({}, a[1] || {}); if (!opt.timeZone) opt.timeZone = TZ;
          return o.call(this, a[0] === undefined ? P.lang : a[0], opt);
        }; });
      });

      // 定位：授权状态和坐标都按目标地区返回
      function pos() { return { coords: { latitude: P.lat + (Math.random() - .5) * .004, longitude: P.lon + (Math.random() - .5) * .004, accuracy: 35, altitude: null, altitudeAccuracy: null, heading: null, speed: null, toJSON: function () { return this; } }, timestamp: Date.now() }; }
      if (navigator.geolocation) {
        var G = Object.getPrototypeOf(navigator.geolocation), wid = 0;
        wrap(G, 'getCurrentPosition', function () { return function getCurrentPosition(ok) { setTimeout(function () { try { ok && ok(pos()); } catch (e) {} }, 120); }; });
        wrap(G, 'watchPosition', function () { return function watchPosition(ok) { var i = ++wid; setTimeout(function () { try { ok && ok(pos()); } catch (e) {} }, 120); return i; }; });
        wrap(G, 'clearWatch', function () { return function clearWatch() {}; });
      }
      if (navigator.permissions && navigator.permissions.query) {
        wrap(Permissions.prototype, 'query', function (o) { return function query(d) {
          if (d && d.name === 'geolocation') return Promise.resolve({ state: 'granted', name: 'geolocation', onchange: null, addEventListener: function () {}, removeEventListener: function () {} });
          return o.apply(this, arguments);
        }; });
      }

      // 请求头里的 Accept-Language
      if (window.fetch) wrap(window, 'fetch', function (o) { return function fetch(input, init) {
        try { var h = new Headers((init && init.headers) || (input && input.headers) || undefined); if (!h.has('Accept-Language')) h.set('Accept-Language', P.al); init = Object.assign({}, init || {}, { headers: h }); } catch (e) {}
        return o.call(this, input, init);
      }; });
      if (window.XMLHttpRequest) wrap(XMLHttpRequest.prototype, 'send', function (o) { return function send() { try { this.setRequestHeader('Accept-Language', P.al); } catch (e) {} return o.apply(this, arguments); }; });
    } catch (e) {} })();
    """#
}
