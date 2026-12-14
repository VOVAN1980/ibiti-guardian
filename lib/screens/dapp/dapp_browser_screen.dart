import 'dart:async';
import 'dapp_approval_dialog.dart';
import 'dapp_start_page.dart';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:ibiti_guardian/services/dapp/dapp_return_navigation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:ibiti_guardian/config/privy_chain_registry.dart';
import 'package:ibiti_guardian/screens/vault/vault_unlock_screen.dart';
import 'package:ibiti_guardian/services/dapp/dapp_permissions.dart';
import 'package:ibiti_guardian/services/dapp/dapp_protocol.dart';
import 'package:ibiti_guardian/services/dapp/dapp_session.dart';
import 'package:ibiti_guardian/services/dapp/dapp_wallet_backend.dart';
import 'package:ibiti_guardian/services/vault/ibiti_vault_service.dart';
import 'package:ibiti_guardian/services/localization_service.dart';

/// Native browser chrome and consent live outside web content.
class DappBrowserScreen extends StatefulWidget {
  final Uri? initialUrl;
  const DappBrowserScreen({super.key, this.initialUrl});
  @override
  State<DappBrowserScreen> createState() => _DappBrowserScreenState();
}

class _DappBrowserScreenState extends State<DappBrowserScreen>
    with WidgetsBindingObserver {
  final _address = TextEditingController();
  final _permissions = SecureDappPermissions();
  final _wallet = GuardianDappWallet();
  late final DappSession _session;
  late final Future<String> _provider;
  InAppWebViewController? _web;
  Uri? _url;
  String? _error;
  int _progress = 0;
  BuildContext? _dialogContext;
  String _walletFingerprint = '';

  /// The start page (popular sites) is over the web view.
  bool _home = true;

  /// A site chosen before the web view was ready; opened once it is.
  String? _pendingUrl;
  LocalizationService get _loc => LocalizationService.instance;

  @override
  void initState() {
    super.initState();
    _home = widget.initialUrl == null;
    _session = DappSession(
        wallet: _wallet,
        permissions: _permissions,
        approve: _approve,
        authenticate: () async {
          if (!mounted) return false;
          return VaultUnlockScreen.requireAuth(context, forceSetup: true);
        });
    _provider = rootBundle.loadString('assets/dapp/guardian_provider.js');
    _walletFingerprint =
        '${_wallet.account.toLowerCase()}|${_wallet.available}';
    WidgetsBinding.instance.addObserver(this);
    IBITIVaultService.instance.addListener(_walletChanged);
    // Plugin debug logs can include message/signature content.
    PlatformInAppWebViewController.debugLoggingSettings.enabled = false;
  }

  void _walletChanged() {
    final next = '${_wallet.account.toLowerCase()}|${_wallet.available}';
    if (next == _walletFingerprint) return;
    _walletFingerprint = next;
    _session.invalidate();
    _dismissConsent();
    if (mounted) setState(() {});
    unawaited(_web?.reload() ?? Future<void>.value());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _session.invalidate();
      _dismissConsent();
    }
  }

  void _dismissConsent() {
    final dialog = _dialogContext;
    _dialogContext = null;
    if (dialog != null && dialog.mounted) Navigator.of(dialog).pop(false);
  }

  @override
  void dispose() {
    _session.close();
    IBITIVaultService.instance.removeListener(_walletChanged);
    WidgetsBinding.instance.removeObserver(this);
    _address.dispose();
    super.dispose();
  }

  Future<void> _open(String raw) async {
    try {
      final url = DappOrigin.httpsUrl(
          raw.contains('://') ? raw.trim() : 'https://${raw.trim()}');
      if (mounted && _home) setState(() => _home = false);
      final web = _web;
      if (web == null) {
        _pendingUrl = url.toString();
        return;
      }
      _session.navigate(null);
      _dismissConsent();
      await web.loadUrl(urlRequest: URLRequest(url: WebUri.uri(url)));
      if (mounted) {
        setState(() {
          _error = null;
        });
      }
    } on DappError {
      if (mounted) {
        setState(() {
          _error = _loc.t('scrDappInvalidHttps',
              {'default': 'Enter a valid HTTPS address.'});
        });
      }
    }
  }

  Future<void> _receive(WebMessage? message, WebUri? sourceOrigin,
      bool isMainFrame, PlatformJavaScriptReplyProxy reply) async {
    int? id;
    Map<String, dynamic> output;
    try {
      if (message?.data is! String || sourceOrigin == null) {
        throw const DappError(-32600, 'Invalid browser message.');
      }
      final request = DappRpcRequest.decode(message!.data as String);
      id = request.id;
      final current = await _web?.getUrl();
      if (current == null ||
          DappOrigin.canonical(current.toString()) !=
              DappOrigin.canonical(sourceOrigin.toString())) {
        throw const DappError(4100, 'Website origin changed.');
      }
      final result = await _session.handle(request,
          sourceOrigin: sourceOrigin.toString(), isMainFrame: isMainFrame);
      final authorized = _wallet.available &&
          await _permissions.has(sourceOrigin.toString(), _wallet.account);
      output = {
        'id': id,
        'result': result,
        'state': {
          'chainId': hexQuantity(BigInt.from(_session.chainId)),
          'accounts': authorized ? [_wallet.account] : <String>[],
        }
      };
      if (kDebugMode) debugPrint('[DappBridge] request=$id status=success');
    } on DappError catch (error) {
      if (kDebugMode) {
        debugPrint(
            '[DappBridge] request=$id status=rejected code=${error.code}');
      }
      output = {'id': id, 'error': error.toJson()};
      if (mounted && error.code != 4001) {
        setState(() {
          _error = switch (error.message) {
            'Your policy does not allow this contract or address.' =>
              _loc.t('scrDappErrPolicy', {'default': error.message}),
            'Contract code is not a reviewed receiver.' =>
              _loc.t('scrDappErrReceiver', {'default': error.message}),
            'The simulated withdrawal does not match its payout.' =>
              _loc.t('scrDappErrSimulation', {'default': error.message}),
            'Withdrawal token or deadline is invalid.' =>
              _loc.t('scrDappErrQuote', {'default': error.message}),
            'EPK cannot verify this contract call against your spending limits.' =>
              _loc.t('scrDappErrEpkSpend', {'default': error.message}),
            'Spending authorizations require a dedicated EPK permit validator.' =>
              _loc.t('scrDappErrPermit', {'default': error.message}),
            'Not enough native coin to pay value and network fees.' =>
              _loc.t('scrDappErrNoGas', {'default': error.message}),
            'Unlock your Guardian EVM wallet first.' =>
              _loc.t('scrDappErrUnlock', {'default': error.message}),
            'Guardian protection is paused.' =>
              _loc.t('scrDappErrPaused', {'default': error.message}),
            _ => _loc.t('scrDappErrRejected', {
                'code': error.code,
                'default': 'The wallet rejected the website request '
                    '(code {code}).',
              }),
          };
        });
      }
    } catch (error) {
      if (kDebugMode) {
        debugPrint(
            '[DappBridge] request=$id status=error type=${error.runtimeType}');
      }
      output = {
        'id': id,
        'error':
            const DappError(-32603, 'Guardian could not complete the request.')
                .toJson()
      };
    }
    // ReplyProxy belongs to the originating document. Never evaluate a callback
    // in whatever page happens to be visible after an await.
    if (!mounted) return;
    try {
      await reply.postMessage(WebMessage(data: jsonEncode(output)));
    } catch (_) {}
  }

  String _title(DappApproval request) => request.warnings
          .contains('oneTimeReceive')
      ? _loc.t('scrDappTitleReceivePayout', {'default': 'Receive payout'})
      : switch (request.method) {
          'connect' =>
            _loc.t('scrDappTitleConnect', {'default': 'Connect website'}),
          'switchChain' => _loc.t('scrDappTitleSwitchChain',
              {'default': 'Switch website network'}),
          'personal_sign' =>
            _loc.t('scrDappTitleSignMessage', {'default': 'Sign message'}),
          'eth_signTypedData_v4' =>
            _loc.t('scrDappTitleSignTyped', {'default': 'Sign typed data'}),
          _ => _loc.t('scrDappTitleConfirmTx',
              {'default': 'Confirm transaction'}),
        };

  String _warning(String key) => switch (key) {
        'messageAuthorization' => _loc.t('scrDappWarnMessageAuth', {
            'default':
                'A signature may authorize access. Read the complete message.'
          }),
        'typedAuthorization' => _loc.t('scrDappWarnTypedAuth', {
            'default':
                'Typed signatures may authorize actions without further confirmation.'
          }),
        'tokenApproval' => _loc.t('scrDappWarnTokenApproval', {
            'default':
                'The website requests token spending permission. Check the spender and amount.'
          }),
        'unlimitedApproval' => _loc.t('scrDappWarnUnlimited',
            {'default': 'Unlimited token spending permission.'}),
        'verifiedReceive' => _loc.t('scrDappWarnVerifiedReceive', {
            'default':
                'Receive payout: contract code, recipient and exact token credit were checked in simulation. Your wallet pays only the network fee. Network state can change before inclusion.'
          }),
        'oneTimeReceive' => _loc.t('scrDappWarnOneTimeReceive', {
            'default':
                'You authorize only this payout with the displayed fee. The contract is not added to trusted contracts. Another transaction needs a new confirmation.'
          }),
        'unverifiedTokenChanges' => _loc.t('scrDappWarnUnverifiedTokens', {
            'default':
                'Token changes have not been decoded. This is a contract call, not a simple transfer.'
          }),
        _ => _loc.t('scrDappWarnSimulated', {
            'default':
                'The network checked execution and gas. This does not guarantee contract safety or all token changes.'
          }),
      };

  Future<bool> _approve(DappApproval request) async {
    if (!mounted) return false;
    final result = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialog) {
          _dialogContext = dialog;
          return DappApprovalDialog(
            title: Text(_title(request)),
            content: SizedBox(
                width: double.maxFinite,
                child: SingleChildScrollView(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SelectableText(request.origin,
                            style: const TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.bold,
                                color: Colors.cyan)),
                        const SizedBox(height: 12),
                        Text(
                            '${_loc.t('fieldNetwork', {'default': 'Network'})}: ${PrivyChainRegistry.getEvmChain(request.chainId)?.displayName ?? request.chainId}'),
                        SelectableText(
                            '${_loc.t('shellWallet', {'default': 'Wallet'})}: ${request.account}'),
                        for (final entry in request.transactionDetails.entries)
                          Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: SelectableText('${switch (entry.key) {
                                'operation' => _loc.t('scrDappDetailOperation',
                                    {'default': 'Operation'}),
                                'receiveAmount' => _loc.t(
                                    'scrDappDetailReceive',
                                    {'default': 'You receive'}),
                                'receiveToken' => _loc.t(
                                    'scrDappDetailTokenContract',
                                    {'default': 'Token contract'}),
                                'recipient' => _loc.t(
                                    'scrDappDetailPayoutRecipient',
                                    {'default': 'Payout recipient'}),
                                'outgoingAssets' => _loc.t(
                                    'scrDappDetailAssetSpend',
                                    {'default': 'Asset spend excluding fee'}),
                                'target' => _loc.t('scrDappDetailTarget',
                                    {'default': 'Contract / recipient'}),
                                'nativeValue' => _loc.t(
                                    'scrDappDetailNativeValue',
                                    {'default': 'Outgoing native coin'}),
                                'tokenRecipient' =>
                                  request.warnings.contains('tokenApproval')
                                      ? _loc.t('scrDappDetailSpender',
                                          {'default': 'Authorized spender'})
                                      : _loc.t('scrDappDetailTokenRecipient',
                                          {'default': 'Token recipient'}),
                                _ => _loc.t('scrDappDetailAmount',
                                    {'default': 'Token / allowance amount'}),
                              }}: ${entry.value == 'verifiedReceive' ? _loc.t('scrDappValueReceivePayout', {'default': 'Receive payout'}) : entry.value}')),
                        if (request.method == 'connect')
                          Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: Text(_loc.t('scrDappConnectNote', {
                                'default':
                                    'The website can see your address. Each signature requires separate approval. You can revoke access.'
                              }))),
                        if (request.fee != null)
                          Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: Text(
                                  '${_loc.t('scrDappMaxFee', {'default': 'Estimated maximum network fee'})}: ${request.fee}')),
                        for (final warning in request.warnings)
                          Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: Text(_warning(warning),
                                  style: const TextStyle(color: Colors.amber))),
                        if (request.method != 'connect' &&
                            request.method != 'switchChain') ...[
                          const SizedBox(height: 16),
                          SelectableText(request.content,
                              style: const TextStyle(
                                  fontFamily: 'monospace', fontSize: 13)),
                        ],
                      ]),
                )),
            rejectLabel: _loc.t('scrDappReject', {'default': 'Reject'}),
            approveLabel: request.method == 'connect'
                ? _loc.t('scrDappConnect', {'default': 'Connect'})
                : request.warnings.contains('oneTimeReceive')
                    ? _loc.t('scrDappAuthorizePayout',
                        {'default': 'Authorize this payout'})
                    : _loc.t('commonContinue', {'default': 'Continue'}),
          );
        });
    _dialogContext = null;
    return result ?? false;
  }

  Future<void> _sites() async {
    final origins = await _permissions.origins();
    if (!mounted) return;
    await showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
              title: Text(_loc.t('scrDappConnectedSites',
                  {'default': 'Connected websites'})),
              content: SizedBox(
                  width: double.maxFinite,
                  child: origins.isEmpty
                      ? Text(_loc.t('scrDappNoPermissions',
                          {'default': 'No website permissions.'}))
                      : ListView(
                          shrinkWrap: true,
                          children: origins
                              .map((origin) => ListTile(
                                    title: Text(origin),
                                    trailing: IconButton(
                                        icon: const Icon(Icons.link_off),
                                        onPressed: () async {
                                          _session.invalidate();
                                          await _permissions.revoke(origin);
                                          if (dialog.mounted) {
                                            Navigator.of(dialog).pop();
                                          }
                                          await _web?.reload();
                                        }),
                                  ))
                              .toList())),
              actions: [
                TextButton(
                    onPressed: () => Navigator.of(dialog).pop(),
                    child: Text(_loc.t('btnClose', {'default': 'Close'})))
              ],
            ));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
          title: Text(
              _loc.t('scrDappBrowserTitle', {'default': 'dApp Browser'})),
          actions: [
            IconButton(
                onPressed: _sites,
                icon: const Icon(Icons.verified_user_outlined),
                tooltip: _loc.t('scrDappSitePermissions',
                    {'default': 'Website permissions'}))
      ]),
      body: Column(children: [
        Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(children: [
              const Icon(Icons.lock_outline, size: 18),
              const SizedBox(width: 8),
              Expanded(
                  child: TextField(
                      controller: _address,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      enableSuggestions: false,
                      textInputAction: TextInputAction.go,
                      onSubmitted: _open,
                      decoration:
                          const InputDecoration(hintText: 'https://…'))),
              IconButton(
                  onPressed: () => _open(_address.text),
                  icon: const Icon(Icons.arrow_forward)),
            ])),
        if (_url != null && !_home)
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(children: [
                Expanded(
                    child: Text(_url!.authority,
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 19),
                        overflow: TextOverflow.ellipsis)),
                Text(PrivyChainRegistry.getEvmChain(_session.chainId)
                        ?.displayName ??
                    '')
              ])),
        if (_progress > 0 && _progress < 100)
          LinearProgressIndicator(value: _progress / 100),
        if (_error != null)
          Padding(
              padding: const EdgeInsets.all(12),
              child:
                  Text(_error!, style: const TextStyle(color: Colors.amber))),
        Expanded(
            child: Stack(children: [
          Positioned.fill(
            child: FutureBuilder<String>(
                future: _provider,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return Center(
                        child: Text(_loc.t('scrDappBridgeFailed', {
                      'default': 'The wallet bridge could not be loaded.'
                    })));
                  }
                  if (!snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (defaultTargetPlatform != TargetPlatform.android &&
                      defaultTargetPlatform != TargetPlatform.iOS) {
                    return Center(
                        child: Text(_loc.t('scrDappMobileOnly', {
                      'default':
                          'Wallet browser is available on Android and iOS.'
                    })));
                  }
                  return InAppWebView(
                    initialSettings: InAppWebViewSettings(
                        useShouldOverrideUrlLoading: true,
                        javaScriptEnabled: true,
                        javaScriptCanOpenWindowsAutomatically: false,
                        supportMultipleWindows: false,
                        allowFileAccess: false,
                        allowContentAccess: false,
                        allowFileAccessFromFileURLs: false,
                        allowUniversalAccessFromFileURLs: false,
                        mixedContentMode:
                            MixedContentMode.MIXED_CONTENT_NEVER_ALLOW,
                        safeBrowsingEnabled: true,
                        mediaPlaybackRequiresUserGesture: true,
                        useShouldInterceptRequest: true),
                    onWebViewCreated: (controller) async {
                      _web = controller;
                      if (defaultTargetPlatform == TargetPlatform.android &&
                          (!await WebViewFeature.isFeatureSupported(
                                  WebViewFeature.WEB_MESSAGE_LISTENER) ||
                              !await WebViewFeature.isFeatureSupported(
                                  WebViewFeature.DOCUMENT_START_SCRIPT))) {
                        if (mounted) {
                          setState(() {
                            _error = _loc.t('scrDappUpdateWebView', {
                              'default':
                                  'Update Android System WebView for a secure wallet connection.'
                            });
                          });
                        }
                        return;
                      }
                      await controller.addWebMessageListener(WebMessageListener(
                          jsObjectName: 'guardianWallet',
                          allowedOriginRules: {'*'},
                          onPostMessage: _receive));
                      // On iOS the listener itself is a document-start script.
                      // Register it first so the provider can bind immediately,
                      // before any dApp script performs wallet discovery.
                      await controller.addUserScript(
                          userScript: UserScript(
                              source: snapshot.data!,
                              injectionTime:
                                  UserScriptInjectionTime.AT_DOCUMENT_START,
                              forMainFrameOnly: true));
                      final first =
                          _pendingUrl ?? widget.initialUrl?.toString();
                      _pendingUrl = null;
                      if (first != null) await _open(first);
                    },
                    shouldOverrideUrlLoading: (controller, action) async {
                      final url = action.request.url;
                      if (url?.toString() == DappReturnNavigation.lvsReturn) {
                        final source = await controller.getUrl();
                        if (DappReturnNavigation.allows(
                            source: source?.toString(),
                            target: url.toString(),
                            isMainFrame: action.isForMainFrame)) {
                          _session.invalidate();
                          _dismissConsent();
                          var opened = false;
                          try {
                            opened = await launchUrl(
                                Uri.parse(DappReturnNavigation.lvsReturn),
                                mode: LaunchMode.externalApplication);
                          } catch (_) {}
                          if (mounted) {
                            setState(() {
                              _error = opened
                                  ? null
                                  : _loc.t('scrDappLvsOpenFailed', {
                                      'default':
                                          'Could not open LVS. Open the app manually: your withdrawal status is preserved.'
                                    });
                            });
                          }
                        }
                        return NavigationActionPolicy.CANCEL;
                      }
                      try {
                        if (url == null) return NavigationActionPolicy.CANCEL;
                        DappOrigin.httpsUrl(url.toString());
                        return NavigationActionPolicy.ALLOW;
                      } on DappError {
                        return NavigationActionPolicy.CANCEL;
                      }
                    },
                    shouldInterceptRequest: (_, request) async {
                      if (request.url.scheme == 'http' ||
                          request.url.scheme == 'file' ||
                          request.url.scheme == 'content') {
                        return WebResourceResponse(
                            statusCode: 403,
                            reasonPhrase: 'Blocked',
                            contentType: 'text/plain',
                            data: Uint8List(0));
                      }
                      return null;
                    },
                    onLoadStart: (_, url) {
                      _dismissConsent();
                      try {
                        _session.navigate(url?.toString());
                      } on DappError {
                        _session.navigate(null);
                      }
                      if (mounted) {
                        setState(() {
                          _url = url != null && url.scheme == 'https'
                              ? Uri.parse(url.toString())
                              : null;
                          _address.text = _url?.toString() ?? '';
                          _error = null;
                        });
                      }
                    },
                    onProgressChanged: (_, progress) {
                      if (mounted) {
                        setState(() {
                          _progress = progress;
                        });
                      }
                    },
                    onLoadStop: (_, __) {
                      if (mounted) setState(() {});
                    },
                    // Let the OS validate certificates. In particular, iOS
                    // sends this challenge even for valid certificates; CANCEL
                    // would block all HTTPS, PROCEED would bypass TLS checks.
                    onReceivedServerTrustAuthRequest: (_, __) async => null,
                    onPermissionRequest: (_, request) async =>
                        PermissionResponse(
                            resources: request.resources,
                            action: PermissionResponseAction.DENY),
                    onCreateWindow: (_, __) async => false,
                    onReceivedError: (_, request, __) {
                      if (request.isForMainFrame == true) {
                        _session.navigate(null);
                        if (mounted) {
                          setState(() {
                            _error = _loc.t('scrDappLoadFailed', {
                              'default':
                                  'The website could not be loaded securely.'
                            });
                          });
                        }
                      }
                    },
                  );
                })),
          if (_home)
            Positioned.fill(
              child: DappStartPage(onOpen: (url) {
                _address.text = url;
                _open(url);
              }),
            ),
        ])),
        // Edge-to-edge (Android 15+): the toolbar sits above the system
        // navigation bar, not under it.
        SafeArea(
          top: false,
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          IconButton(
              onPressed: () {
                _address.clear();
                setState(() => _home = true);
              },
              icon: const Icon(Icons.home_outlined),
              tooltip: _loc.t('dappHome', {'default': 'Home'})),
          IconButton(
              onPressed: () async {
                if (_home) {
                  // Back from the start page returns to the open site.
                  if (_url != null) {
                    _address.text = _url.toString();
                    setState(() => _home = false);
                  }
                  return;
                }
                if (await _web?.canGoBack() ?? false) await _web?.goBack();
              },
              icon: const Icon(Icons.arrow_back)),
          IconButton(
              onPressed: () => _web?.reload(), icon: const Icon(Icons.refresh)),
          IconButton(
              onPressed: () async {
                if (await _web?.canGoForward() ?? false) {
                  await _web?.goForward();
                }
              },
              icon: const Icon(Icons.arrow_forward)),
          ]),
        ),
      ]),
    );
  }
}
