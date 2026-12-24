import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'i18n.dart';
import 'store.dart';

/// Google or Microsoft sign-in through the system browser. The app never sees the account password.
///
/// Windows receives the result on a temporary local address, Android through a runleo:// link.
class Sso {
  Sso(this.store, {Future<bool> Function(Uri)? openBrowser}) : _open = openBrowser ?? _launch;

  final Store store;
  final Future<bool> Function(Uri) _open;
  HttpServer? _server;

  static const _channel = MethodChannel('runleo/sso');

  static Future<bool> _launch(Uri uri) => launchUrl(uri, mode: LaunchMode.externalApplication);

  static String _secret() {
    final random = Random.secure();
    return base64Url.encode([for (var i = 0; i < 32; i++) random.nextInt(256)]).replaceAll('=', '');
  }

  static String challenge(String verifier) =>
      base64Url.encode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', '');

  Future<void> _openStart(Json request, String provider, String redirect) async {
    final uri = Uri.parse('${request['server']}/api/oauth/start/$provider').replace(queryParameters: {
      'redirect': redirect,
      'state': request['state'],
      'challenge': challenge(request['verifier'] as String),
      'lang': language,
    });
    if (!await _open(uri)) throw ApiException(tr('Could not open the browser'));
  }

  /// Returns true when signed in, false when cancelled or when the result will arrive later (Android).
  Future<bool> signIn(String address, String provider) async {
    await cancel();
    final request = {'server': Store.normalizeServer(address), 'state': _secret(), 'verifier': _secret()};
    if (Platform.isAndroid) {
      // Android may close the app while the browser is open, so the request is kept in the data file.
      store.setSetting('sso', request);
      await store.save();
      await _openStart(request, provider, 'runleo://auth');
      return false;
    }
    final server = _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final timeout = Timer(const Duration(minutes: 10), cancel);
    try {
      await _openStart(request, provider, 'http://127.0.0.1:${server.port}/');
      await for (final r in server) {
        final mine = r.uri.path == '/' && r.uri.queryParameters['state'] == request['state'];
        r.response
          ..statusCode = mine ? 200 : 404
          ..headers.contentType = ContentType.html
          ..write(mine ? _page : '');
        await r.response.close();
        if (!mine) continue;
        await _finish(request, r.uri);
        return true;
      }
      return false;
    } finally {
      timeout.cancel();
      await server.close(force: true);
      if (_server == server) _server = null;
    }
  }

  String get _page => '<!doctype html><meta charset="utf-8"><title>RunLeo</title>'
      '<body style="font:24px system-ui,sans-serif;text-align:center;margin:20vh 24px;color:#17211f;background:#f5fbf9">'
      '${tr('Return to RunLeo. You can close this page.')}';

  Future<void> cancel() async {
    await _server?.close(force: true);
    _server = null;
    if (store.settings['sso'] != null) store.setSetting('sso', null);
  }

  /// Android: picks up the result once the browser has brought the app back. Returns true when signed in.
  Future<bool> resume() async {
    if (!Platform.isAndroid) return false;
    final link = await _channel.invokeMethod<String>('takeResult');
    final request = store.settings['sso'];
    if (link == null || request is! Map) return false;
    final uri = Uri.parse(link);
    if (uri.queryParameters['state'] != request['state']) return false;
    store.setSetting('sso', null);
    await _finish(Json.from(request), uri);
    return true;
  }

  Future<void> _finish(Json request, Uri result) async {
    final code = result.queryParameters['code'];
    if (code == null) {
      throw ApiException(switch (result.queryParameters['error']) {
        'cancelled' => tr('Sign-in was cancelled'),
        'not_allowed' => tr('This account has no access. Ask the server administrator to add it.'),
        'no_email' => tr('The provider did not confirm the email address of this account'),
        'disabled' => tr('Your access has been turned off by the server administrator'),
        _ => tr('Sign-in failed. Please try again.'),
      });
    }
    await store.exchangeCode(
        request['server'] as String, code, request['verifier'] as String, Platform.localHostname);
  }
}
