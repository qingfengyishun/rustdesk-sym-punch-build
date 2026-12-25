// Minimal CrossDesk-inspired single-canvas desktop home layout.
//
// Design goals:
// - Zero redundant left sidebar (top tab bar already has Home / Settings)
// - Compact, crisp two-column top bar: Local Desktop (ID/Password) + Connect
// - Unified bottom device area with clean segmented tabs (Recent / Favorites / LAN / All)
// - Refined, compact 1-tier device cards with high-contrast OS icon badges

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/connection_page.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';

enum _DeviceTab { recent, favorites, lan }

class UuHomeView extends StatefulWidget {
  final Widget assistHeader;
  final Widget idBoard;
  final Widget passwordBoard;
  final Widget helpCards;
  final Widget? sidebarFooter;

  const UuHomeView({
    Key? key,
    required this.assistHeader,
    required this.idBoard,
    required this.passwordBoard,
    required this.helpCards,
    this.sidebarFooter,
  }) : super(key: key);

  @override
  State<UuHomeView> createState() => _UuHomeViewState();
}

class _UuHomeViewState extends State<UuHomeView> {
  _DeviceTab _tab = _DeviceTab.recent;
  final IDTextEditingController _idController = IDTextEditingController();
  List<Peer> _relayPeers = [];
  bool _syncingRelay = false;

  void _recentListener() => _onPeersChanged(gFFI.recentPeersModel);
  void _favListener() => _onPeersChanged(gFFI.favoritePeersModel);
  void _lanListener() => _onPeersChanged(gFFI.lanPeersModel);

  @override
  void initState() {
    super.initState();
    gFFI.recentPeersModel.addListener(_recentListener);
    gFFI.favoritePeersModel.addListener(_favListener);
    gFFI.lanPeersModel.addListener(_lanListener);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      bind.mainLoadRecentPeers();
      bind.mainLoadFavPeers();
      bind.mainLoadLanPeers();
      _syncRelayPeers();
      if (_idController.text.isEmpty) {
        bind.mainGetLastRemoteId().then((lastRemoteId) {
          if (mounted && _idController.text.isEmpty && lastRemoteId.isNotEmpty) {
            _idController.id = lastRemoteId;
          }
        });
      }
    });
  }

  @override
  void dispose() {
    gFFI.recentPeersModel.removeListener(_recentListener);
    gFFI.favoritePeersModel.removeListener(_favListener);
    gFFI.lanPeersModel.removeListener(_lanListener);
    _idController.dispose();
    super.dispose();
  }

  List<Peer> get _recentDevices {
    final favs = gFFI.favoritePeersModel.peers;
    final recents = gFFI.recentPeersModel.peers;
    final selfId = gFFI.serverModel.serverId.text.replaceAll(' ', '').trim();
    final seen = <String>{};
    final merged = <Peer>[];
    for (final p in [...favs, ...recents, ..._relayPeers]) {
      if (p.id.isEmpty || p.id == selfId) continue;
      if (seen.add(p.id)) {
        merged.add(p);
      }
    }
    return merged;
  }

  List<Peer> get _currentTabDevices {
    switch (_tab) {
      case _DeviceTab.recent:
        return _recentDevices;
      case _DeviceTab.favorites:
        return gFFI.favoritePeersModel.peers;
      case _DeviceTab.lan:
        return gFFI.lanPeersModel.peers;
    }
  }

  String _extractHost(String server) {
    final trimmed = server.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return Uri.tryParse(trimmed)?.host ?? '';
    }
    final colonIdx = trimmed.indexOf(':');
    return colonIdx > 0 ? trimmed.substring(0, colonIdx) : trimmed;
  }

  Future<void> _syncRelayPeers({bool showFeedback = false}) async {
    if (_syncingRelay) return;
    final hostRaw =
        (await bind.mainGetOption(key: 'custom-rendezvous-server')).trim();
    final apiRaw = (await bind.mainGetOption(key: 'api-server')).trim();
    final key = (await bind.mainGetOption(key: 'key')).trim();
    if (key.isEmpty || (hostRaw.isEmpty && apiRaw.isEmpty)) {
      if (showFeedback) {
        showToast(translate('请先导入中继服务器配置'));
      }
      return;
    }
    final Uri uri;
    if (apiRaw.isNotEmpty &&
        (apiRaw.startsWith('http://') || apiRaw.startsWith('https://'))) {
      final base = apiRaw.endsWith('/')
          ? apiRaw.substring(0, apiRaw.length - 1)
          : apiRaw;
      uri = Uri.parse('$base/api/peers');
    } else {
      final host = _extractHost(hostRaw);
      if (host.isEmpty) return;
      uri = Uri.parse('http://$host:21114/api/peers');
    }

    if (mounted) setState(() => _syncingRelay = true);
    HttpClient? client;
    try {
      client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
      final req = await client.getUrl(uri);
      req.headers.set('X-Relay-Key', key);
      final resp = await req.close().timeout(const Duration(seconds: 5));
      final body = await resp.transform(utf8.decoder).join();
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(body);
        final list = (decoded is Map && decoded['peers'] is List)
            ? decoded['peers'] as List
            : const [];
        final peers = <Peer>[];
        for (final item in list) {
          if (item is! Map) continue;
          final id = (item['id'] ?? '').toString().trim();
          final ip = (item['ip'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          peers.add(Peer(
            id: id,
            username: '',
            hostname: ip,
            alias: '',
            platform: '',
            tags: [],
            hash: '',
            password: '',
            forceAlwaysRelay: false,
            rdpPort: '',
            rdpUsername: '',
            loginName: '',
            device_group_name: '',
            note: '',
          ));
        }
        if (mounted) {
          setState(() => _relayPeers = peers);
        }
        final allIds = _recentDevices.map((p) => p.id).toList();
        if (allIds.isNotEmpty) {
          bind.queryOnlines(ids: allIds);
        }
        if (showFeedback) {
          showToast('已同步 ${peers.length} 台服务器设备');
        }
      } else if (showFeedback) {
        showToast('同步失败 (HTTP ${resp.statusCode})');
      }
    } catch (_) {
      if (showFeedback) {
        showToast('无法连接中继设备接口 (${uri.host}:${uri.port})');
      }
    } finally {
      client?.close(force: true);
      if (mounted) setState(() => _syncingRelay = false);
    }
  }

  Future<void> _showImportRelayDialog() async {
    final controller = TextEditingController();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    await showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          title: Row(
            children: [
              Icon(Icons.vpn_key_rounded, size: 19, color: MyTheme.accent),
              const SizedBox(width: 8),
              const Text('导入中继凭证并同步设备', style: TextStyle(fontSize: 15.5)),
            ],
          ),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '粘贴 RustDesk 中继服务器导出的配置字符串，将自动保存中继配置并拉取该服务器下的全部设备。',
                  style: TextStyle(fontSize: 12.5, color: _mutedText(ctx)),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  maxLines: 3,
                  style: const TextStyle(fontSize: 12.5, fontFamily: 'WorkSans'),
                  decoration: InputDecoration(
                    hintText: '粘贴中继配置文本...',
                    filled: true,
                    fillColor: isDark
                        ? const Color(0xFF0F172A)
                        : const Color(0xFFF8FAFC),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: _cardBorder(ctx)),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                final data = await Clipboard.getData(Clipboard.kTextPlain);
                if (data?.text != null && data!.text!.isNotEmpty) {
                  controller.text = data.text!.trim();
                }
              },
              child: const Text('从剪贴板粘贴'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(translate('Cancel')),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: MyTheme.accent,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
              ),
              onPressed: () async {
                final raw = controller.text.trim();
                if (raw.isEmpty) return;
                try {
                  final cfg = ServerConfig.decode(raw);
                  if (cfg.idServer.isEmpty && cfg.relayServer.isEmpty) {
                    showToast('配置文本无效');
                    return;
                  }
                  await bind.mainSetOption(
                      key: 'custom-rendezvous-server', value: cfg.idServer);
                  await bind.mainSetOption(
                      key: 'relay-server', value: cfg.relayServer);
                  if (cfg.apiServer.isNotEmpty) {
                    await bind.mainSetOption(
                        key: 'api-server', value: cfg.apiServer);
                  }
                  await bind.mainSetOption(key: 'key', value: cfg.key);
                  if (ctx.mounted) Navigator.of(ctx).pop();
                  showToast('已导入中继配置，正在同步设备...');
                  await _syncRelayPeers(showFeedback: true);
                } catch (_) {
                  showToast('配置文本格式不正确');
                }
              },
              child: const Text('导入并同步'),
            ),
          ],
        );
      },
    );
    controller.dispose();
  }

  void _onPeersChanged(Peers model) {
    if (!mounted) return;
    if (model.event == UpdateEvent.load) {
      final devices = _recentDevices;
      if (devices.isNotEmpty) {
        bind.queryOnlines(ids: devices.map((p) => p.id).toList());
      }
    }
    setState(() {});
  }

  String _peerName(Peer peer) {
    if (peer.alias.isNotEmpty) return peer.alias;
    if (peer.hostname.isNotEmpty) return peer.hostname;
    if (peer.username.isNotEmpty) return peer.username;
    return formatID(peer.id);
  }

  Color _surfaceBg(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark ? const Color(0xFF0F172A) : const Color(0xFFF3F7FC);
  }

  Color _cardBg(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark ? const Color(0xFF1E293B) : Colors.white;
  }

  Color _cardBorder(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0);
  }

  Color _mutedText(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: _surfaceBg(context),
      child: Column(
        children: [
          Expanded(child: _buildHomeCanvas(context)),
          Divider(height: 1, color: _cardBorder(context)),
          Container(
            color: _cardBg(context),
            child: OnlineStatusWidget(),
          ),
        ],
      ),
    );
  }

  Widget _buildHomeCanvas(BuildContext context) {
    final devices = _currentTabDevices;
    final onlineCount = devices.where((p) => p.online).length;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(22, 16, 22, 20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              widget.assistHeader,
              // Compact two-column top workspace
              LayoutBuilder(
                builder: (context, constraints) {
                  final twoCol = constraints.maxWidth >= 660;
                  final localCard = _buildLocalCard(context);
                  final remoteCard = _buildRemoteConnectCard(context);
                  if (twoCol) {
                    return IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(flex: 11, child: localCard),
                          const SizedBox(width: 14),
                          Expanded(flex: 12, child: remoteCard),
                        ],
                      ),
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      localCard,
                      const SizedBox(height: 12),
                      remoteCard,
                    ],
                  );
                },
              ),
              // Slim service / update strip (now single-line, subtle)
              widget.helpCards,
              const SizedBox(height: 18),
              // Unified segmented tab bar + online summary + refresh
              Row(
                children: [
                  _buildTabBar(context),
                  const Spacer(),
                  if (devices.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 9, vertical: 3),
                      decoration: BoxDecoration(
                        color: const Color(0xFF22C55E).withOpacity(0.12),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '$onlineCount/${devices.length} ${translate('在线')}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF16A34A),
                        ),
                      ),
                    ),
                  const SizedBox(width: 6),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 0),
                      minimumSize: const Size(0, 30),
                      side: BorderSide(color: _cardBorder(context)),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    onPressed: _showImportRelayDialog,
                    icon: Icon(Icons.vpn_key_rounded,
                        size: 14, color: MyTheme.accent),
                    label: Text(
                      _syncingRelay ? '同步中...' : '中继凭证',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: MyTheme.accent,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: translate('刷新'),
                    iconSize: 18,
                    visualDensity: VisualDensity.compact,
                    color: _mutedText(context),
                    onPressed: () {
                      bind.mainLoadRecentPeers();
                      bind.mainLoadFavPeers();
                      bind.mainLoadLanPeers();
                      _syncRelayPeers(showFeedback: true);
                      if (_recentDevices.isNotEmpty) {
                        bind.queryOnlines(
                            ids: _recentDevices.map((p) => p.id).toList());
                      }
                    },
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (devices.isEmpty)
                _buildEmptyState(context)
              else
                _buildDeviceGrid(context, devices),
            ],
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------ Top Cards (Compact)

  Widget _buildLocalCard(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: _cardBg(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _cardBorder(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.laptop_mac_rounded, size: 16, color: MyTheme.accent),
              const SizedBox(width: 7),
              Text(
                translate('本机设备'),
                style:
                    const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: 10),
          widget.idBoard,
          widget.passwordBoard,
        ],
      ),
    );
  }

  Widget _buildRemoteConnectCard(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: _cardBg(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _cardBorder(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.cast_connected_rounded,
                      size: 16, color: Color(0xFF10B981)),
                  const SizedBox(width: 7),
                  Text(
                    translate('控制远程桌面'),
                    style: const TextStyle(
                        fontSize: 13.5, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _idController,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: TextInputType.visiblePassword,
                style: const TextStyle(
                    fontFamily: 'WorkSans',
                    fontSize: 19,
                    fontWeight: FontWeight.w600,
                    height: 1.35),
                maxLines: 1,
                cursorColor: MyTheme.accent,
                decoration: InputDecoration(
                  filled: true,
                  fillColor:
                      isDark ? const Color(0xFF0F172A) : const Color(0xFFF8FAFC),
                  counterText: '',
                  hintText: translate('Enter Remote ID'),
                  hintStyle: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w400,
                      color: _mutedText(context)),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: _cardBorder(context)),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: _cardBorder(context)),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: MyTheme.accent, width: 1.5),
                  ),
                ),
                inputFormatters: [IDTextInputFormatter()],
                onSubmitted: (_) => _onConnect(),
              ).workaroundFreezeLinuxMint(),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 40,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: MyTheme.accent,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        textStyle: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w600),
                      ),
                      onPressed: _onConnect,
                      icon: const Icon(Icons.arrow_forward_rounded, size: 17),
                      label: Text(translate('Connect')),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  height: 40,
                  width: 40,
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF0F172A)
                        : const Color(0xFFF8FAFC),
                    border: Border.all(color: _cardBorder(context)),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: PopupMenuButton<String>(
                    tooltip: translate('More'),
                    icon: const Icon(Icons.more_horiz_rounded, size: 18),
                    padding: EdgeInsets.zero,
                    onSelected: (value) {
                      switch (value) {
                        case 'file':
                          _onConnect(isFileTransfer: true);
                          break;
                        case 'camera':
                          _onConnect(isViewCamera: true);
                          break;
                        case 'terminal':
                          _onConnect(isTerminal: true);
                          break;
                        case 'tcp':
                          _onConnect(isTcpTunneling: true);
                          break;
                      }
                    },
                    itemBuilder: (context) => [
                      PopupMenuItem(
                          value: 'file',
                          child: Text(translate('Transfer file'))),
                      PopupMenuItem(
                          value: 'camera',
                          child: Text(translate('View camera'))),
                      PopupMenuItem(
                          value: 'terminal',
                          child: Text(translate('Terminal'))),
                      if (isDesktop)
                        PopupMenuItem(
                            value: 'tcp',
                            child: Text(translate('TCP tunneling'))),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------ Segmented Tab Bar

  Widget _buildTabBar(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E293B) : const Color(0xFFE5EDF7),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _tabPill(context, _DeviceTab.recent, translate('最近')),
          _tabPill(context, _DeviceTab.favorites, translate('收藏')),
          _tabPill(context, _DeviceTab.lan, translate('局域网')),
        ],
      ),
    );
  }

  Widget _tabPill(BuildContext context, _DeviceTab tab, String label) {
    final selected = _tab == tab;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return InkWell(
      borderRadius: BorderRadius.circular(7),
      onTap: () => setState(() => _tab = tab),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? (isDark ? const Color(0xFF334155) : Colors.white)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
          boxShadow: selected && !isDark
              ? [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.05),
                    blurRadius: 3,
                    offset: const Offset(0, 1),
                  )
                ]
              : null,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected
                ? (isDark ? Colors.white : const Color(0xFF0F172A))
                : _mutedText(context),
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------ Compact Device Cards

  Widget _buildEmptyState(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 42),
      decoration: BoxDecoration(
        color: _cardBg(context),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _cardBorder(context)),
      ),
      child: Column(
        children: [
          Icon(Icons.devices_other_rounded,
              size: 32, color: _mutedText(context).withOpacity(0.6)),
          const SizedBox(height: 8),
          Text(
            translate('暂无设备记录'),
            style: TextStyle(fontSize: 13, color: _mutedText(context)),
          ),
        ],
      ),
    );
  }

  Widget _buildDeviceGrid(BuildContext context, List<Peer> devices) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final cols = width >= 920
            ? 3
            : width >= 560
                ? 2
                : 1;
        const spacing = 10.0;
        final itemWidth = (width - spacing * (cols - 1)) / cols;
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: devices
              .map((peer) => SizedBox(
                    width: itemWidth,
                    child: _buildCompactDeviceCard(context, peer),
                  ))
              .toList(),
        );
      },
    );
  }

  Widget _buildCompactDeviceCard(BuildContext context, Peer peer) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: _cardBg(context),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: _cardBorder(context)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => connect(context, peer.id),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              // High-contrast OS icon badge with corner online dot
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: peer.online
                          ? const Color(0xFF2563EB)
                          : (isDark
                              ? const Color(0xFF334155)
                              : const Color(0xFF94A3B8)),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Center(
                      child: getPlatformImage(peer.platform, size: 19),
                    ),
                  ),
                  Positioned(
                    right: -2,
                    bottom: -2,
                    child: Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: peer.online
                            ? const Color(0xFF22C55E)
                            : const Color(0xFFCBD5E1),
                        border: Border.all(
                          color: _cardBg(context),
                          width: 1.8,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 11),
              // Name + formatted ID
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _peerName(peer),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      formatID(peer.id),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontFamily: 'WorkSans',
                        color: _mutedText(context),
                      ),
                    ),
                  ],
                ),
              ),
              // Subtle quick actions
              IconButton(
                tooltip: translate('文件传输'),
                iconSize: 16,
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                padding: EdgeInsets.zero,
                color: _mutedText(context),
                onPressed: () =>
                    connect(context, peer.id, isFileTransfer: true),
                icon: const Icon(Icons.folder_outlined),
              ),
              IconButton(
                tooltip: translate('终端'),
                iconSize: 16,
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                padding: EdgeInsets.zero,
                color: _mutedText(context),
                onPressed: () => connect(context, peer.id, isTerminal: true),
                icon: const Icon(Icons.terminal_rounded),
              ),
              PopupMenuButton<String>(
                tooltip: translate('More'),
                icon: Icon(Icons.more_vert_rounded,
                    size: 16, color: _mutedText(context)),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
                onSelected: (value) =>
                    _onPeerMenuSelected(context, peer, value),
                itemBuilder: (context) => _peerMenuItems(context, peer),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<PopupMenuEntry<String>> _peerMenuItems(
      BuildContext context, Peer peer) {
    final isFav =
        gFFI.favoritePeersModel.peers.any((p) => p.id == peer.id);
    return [
      PopupMenuItem(
        value: 'connect',
        child: Text(translate('Connect')),
      ),
      PopupMenuItem(
        value: 'view_only',
        child: Text(translate('观看模式')),
      ),
      PopupMenuItem(
        value: 'view_camera',
        child: Text(translate('View camera')),
      ),
      if (isWindows && peer.platform == kPeerPlatformWindows)
        PopupMenuItem(
          value: 'rdp',
          child: Text(translate('RDP')),
        ),
      const PopupMenuDivider(),
      PopupMenuItem(
        value: 'rename',
        child: Text(translate('Rename')),
      ),
      PopupMenuItem(
        value: 'fav',
        child: Text(
            translate(isFav ? 'Remove from Favorites' : 'Add to Favorites')),
      ),
      PopupMenuItem(
        value: 'copy_id',
        child: Text(translate('Copy ID')),
      ),
      const PopupMenuDivider(),
      PopupMenuItem(
        value: 'delete',
        child: Text(translate('Delete'),
            style: const TextStyle(color: Colors.red)),
      ),
    ];
  }

  Future<void> _onPeerMenuSelected(
      BuildContext context, Peer peer, String value) async {
    switch (value) {
      case 'connect':
        connect(context, peer.id);
        break;
      case 'view_only':
        await _connectViewOnly(context, peer);
        break;
      case 'view_camera':
        connect(context, peer.id, isViewCamera: true);
        break;
      case 'rdp':
        connect(context, peer.id, isRDP: true);
        break;
      case 'rename':
        final oldName =
            await bind.mainGetPeerOption(id: peer.id, key: 'alias');
        renameDialog(
          oldName: oldName,
          onSubmit: (String newName) async {
            if (newName != oldName) {
              await bind.mainSetPeerAlias(id: peer.id, alias: newName);
              showToast(translate('Successful'));
              bind.mainLoadRecentPeers();
              bind.mainLoadFavPeers();
            }
          },
        );
        break;
      case 'fav':
        final favs = (await bind.mainGetFav()).toList();
        if (favs.contains(peer.id)) {
          favs.remove(peer.id);
        } else {
          favs.add(peer.id);
        }
        await bind.mainStoreFav(favs: favs);
        bind.mainLoadFavPeers();
        showToast(translate('Successful'));
        break;
      case 'copy_id':
        Clipboard.setData(ClipboardData(text: peer.id));
        showToast(translate('Copied'));
        break;
      case 'delete':
        deleteConfirmDialog(() async {
          final favs = (await bind.mainGetFav()).toList();
          if (favs.remove(peer.id)) {
            await bind.mainStoreFav(favs: favs);
            bind.mainLoadFavPeers();
          }
          await bind.mainRemovePeer(id: peer.id);
          bind.mainLoadRecentPeers();
          showToast(translate('Successful'));
        },
            '${translate('Delete')} "${_peerName(peer)}"?');
        break;
    }
  }

  Future<void> _connectViewOnly(BuildContext context, Peer peer) async {
    final oldValue =
        await bind.mainGetPeerOption(id: peer.id, key: kOptionViewOnly);
    await bind.mainSetPeerOption(
        id: peer.id,
        key: kOptionViewOnly,
        value: bool2option(kOptionViewOnly, true));
    await connect(context, peer.id);
    Future.delayed(const Duration(seconds: 5), () async {
      await bind.mainSetPeerOption(
          id: peer.id, key: kOptionViewOnly, value: oldValue);
    });
  }

  void _onConnect({
    bool isFileTransfer = false,
    bool isViewCamera = false,
    bool isTerminal = false,
    bool isTcpTunneling = false,
  }) {
    connect(
      context,
      _idController.id,
      isFileTransfer: isFileTransfer,
      isViewCamera: isViewCamera,
      isTerminal: isTerminal,
      isTcpTunneling: isTcpTunneling,
    );
  }
}
