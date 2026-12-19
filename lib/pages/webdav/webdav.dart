import 'dart:convert';

import 'package:PiliPlus/common/constants.dart';
import 'package:PiliPlus/common/widgets/pair.dart';
import 'package:PiliPlus/utils/device_utils.dart';
import 'package:PiliPlus/utils/runtime_refresh.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:webdav_client/webdav_client.dart' as webdav;

typedef _WebDavConfig = ({
  String uri,
  String username,
  String password,
  String directory,
});

class WebDav {
  _WebDavConfig? _clientConfig;
  webdav.Client? _client;

  WebDav._internal();
  static final WebDav _instance = WebDav._internal();
  factory WebDav() => _instance;

  _WebDavConfig _getConfig() {
    String directory = Pref.webdavDirectory;
    if (!directory.endsWith('/')) {
      directory += '/';
    }
    return (
      uri: Pref.webdavUri,
      username: Pref.webdavUsername,
      password: Pref.webdavPassword,
      directory: '$directory${Constants.appName}',
    );
  }

  Future<webdav.Client> _connect(
    _WebDavConfig config, {
    bool force = false,
  }) async {
    final cachedClient = _client;
    if (!force && cachedClient != null && _clientConfig == config) {
      return cachedClient;
    }

    final client =
        webdav.newClient(
            config.uri,
            user: config.username,
            password: config.password,
          )
          ..setHeaders({'accept-charset': 'utf-8'})
          ..setConnectTimeout(12000)
          ..setReceiveTimeout(12000)
          ..setSendTimeout(12000);

    await client.mkdirAll(config.directory);
    _clientConfig = config;
    _client = client;
    return client;
  }

  Future<Pair<bool, String?>> init() async {
    try {
      await _connect(_getConfig(), force: true);

      return Pair(first: true, second: null);
    } catch (e) {
      return Pair(first: false, second: e.toString());
    }
  }

  String _getFileName() {
    return 'piliplus_settings_${DeviceUtils.platformName}.json';
  }

  /// 先写临时文件，再用 MOVE(overwrite=true) 替换正式备份。
  /// 写入临时文件失败时，远端旧备份不会被提前删除。
  Future<void> _writeBackup(
    webdav.Client client,
    String path,
    String data,
  ) async {
    final tmpPath = '$path.${DeviceUtils.platformName}.tmp';
    await client.write(tmpPath, utf8.encode(data));
    await client.rename(tmpPath, path, true);
  }

  /// 读取远端已有备份用于合并。先列目录区分“文件不存在”和“网络/鉴权失败”：
  /// 前者返回 null（首次备份），后者直接抛出，避免把读取失败误当成首次备份覆盖远端。
  Future<String?> _readBackupOrNull(
    webdav.Client client,
    String directory,
    String path,
  ) async {
    final files = await client.readDir(directory);
    final name = path.substring(path.lastIndexOf('/') + 1);
    if (!files.any((file) => file.name == name)) return null;
    return utf8.decode(await client.read(path));
  }

  /// 备份本机设置：按平台分文件，只导出界面/播放等本机项，不含凭据与共享过滤数据。
  Future<void> backup() async {
    final config = _getConfig();
    final data = GStorage.exportLocalSettings();
    final webdav.Client client;
    try {
      client = await _connect(config);
    } catch (e) {
      SmartDialog.showToast('备份失败，请检查配置: $e');
      return;
    }
    try {
      final path = '${config.directory}/${_getFileName()}';
      await _writeBackup(client, path, data);
      SmartDialog.showToast('已备份本机设置（不含凭据与共享过滤数据）');
    } catch (e) {
      SmartDialog.showToast('备份失败: $e');
    }
  }

  /// 恢复本机设置：只读取本平台文件；共享过滤规则和当前 WebDAV 凭据保持不变。
  Future<void> restore() async {
    final config = _getConfig();
    final webdav.Client client;
    try {
      client = await _connect(config);
    } catch (e) {
      SmartDialog.showToast('恢复失败，请检查配置: $e');
      return;
    }
    try {
      final path = '${config.directory}/${_getFileName()}';
      final data = await client.read(path);
      await GStorage.importLocalSettings(utf8.decode(data));
      SmartDialog.showToast('本机设置已恢复；共享过滤规则与凭据未改动');
    } catch (e) {
      SmartDialog.showToast('恢复失败: $e');
    }
  }

  /// 共享黑名单：固定文件名，所有平台共用一个文件，备份与恢复都只做并集。
  static const String _blacklistFileName = 'piliplus_blacklist.json';

  Future<void> backupBlacklist() async {
    final config = _getConfig();
    final webdav.Client client;
    try {
      client = await _connect(config);
    } catch (e) {
      SmartDialog.showToast('备份失败，请检查配置: $e');
      return;
    }
    try {
      final path = '${config.directory}/$_blacklistFileName';
      final remote = await _readBackupOrNull(client, config.directory, path);
      final merged = <int>{
        ...Pref.blackMids,
        if (remote != null) ...GStorage.parseBlacklist(remote),
      };
      await _writeBackup(client, path, GStorage.exportBlacklist(merged));
      SmartDialog.showToast('已合并备份黑名单 ${merged.length} 人');
    } catch (e) {
      SmartDialog.showToast('备份失败: $e');
    }
  }

  Future<void> restoreBlacklist() async {
    final config = _getConfig();
    final webdav.Client client;
    try {
      client = await _connect(config);
    } catch (e) {
      SmartDialog.showToast('恢复失败，请检查配置: $e');
      return;
    }
    try {
      final path = '${config.directory}/$_blacklistFileName';
      final data = await client.read(path);
      final ids = GStorage.parseBlacklist(utf8.decode(data));
      if (ids.isEmpty) {
        SmartDialog.showToast('备份里没有黑名单');
        return;
      }
      final before = Pref.blackMids.length;
      final total = GStorage.mergeBlacklist(ids);
      SmartDialog.showToast(
        '已合并黑名单：备份 ${ids.length} 人 / 新增 ${total - before} 人 / 共 $total 人',
      );
    } catch (e) {
      SmartDialog.showToast('恢复失败: $e');
    }
  }

  /// 旧版独立标签备份：不再写入，仅在恢复共享规则时兼容读取。
  static const String _legacyBlockTagsFileName = 'piliplus_block_tags.json';

  /// 共享过滤规则：固定文件名，所有平台共用一个文件；包含标签黑名单。
  static const String _filterRulesFileName = 'piliplus_filter_rules.json';

  Future<void> backupFilterRules() async {
    final config = _getConfig();
    final webdav.Client client;
    try {
      client = await _connect(config);
    } catch (e) {
      SmartDialog.showToast('备份失败，请检查配置: $e');
      return;
    }
    try {
      final path = '${config.directory}/$_filterRulesFileName';
      final remote = await _readBackupOrNull(client, config.directory, path);
      final merged = GStorage.mergeFilterRulesForBackup(remote);
      await _writeBackup(client, path, merged.data);
      final skipped = merged.skippedPatterns;
      final skippedTip = skipped.isEmpty
          ? ''
          : '\n⚠️ 以下正则无法无损合并，已按本机规则覆盖：${skipped.join('、')}';
      SmartDialog.showToast('已合并备份共享过滤规则$skippedTip');
    } catch (e) {
      SmartDialog.showToast('备份失败: $e');
    }
  }

  Future<void> restoreFilterRules() async {
    final config = _getConfig();
    final webdav.Client client;
    try {
      client = await _connect(config);
    } catch (e) {
      SmartDialog.showToast('恢复失败，请检查配置: $e');
      return;
    }
    try {
      final path = '${config.directory}/$_filterRulesFileName';
      final data = await client.read(path);
      final rawData = utf8.decode(data);
      final rules = GStorage.parseFilterRules(rawData);
      if (rules.isEmpty) {
        SmartDialog.showToast('备份里没有共享过滤规则');
        return;
      }
      // 迁移兼容：旧版客户端可能仍把标签单独备份在旧文件里。
      // 新版本（version >= 3）只认共享规则自身，避免旧文件把已删除的标签加回来。
      if (GStorage.isLegacyFilterRulesBackup(rawData)) {
        final legacy = await _readBackupOrNull(
          client,
          config.directory,
          '${config.directory}/$_legacyBlockTagsFileName',
        );
        if (legacy != null) {
          final legacyTags = GStorage.parseBlockTags(legacy);
          if (legacyTags.trim().isNotEmpty) {
            final existing = rules[SettingBoxKey.blockSearchTags];
            rules[SettingBoxKey.blockSearchTags] =
                '${existing is String ? existing : ''}\n$legacyTags';
          }
        }
      }
      final res = GStorage.mergeFilterRules(rules);
      refreshFilterState();
      final skipped = res.skippedPatterns;
      final skippedTip = skipped.isEmpty
          ? ''
          : '\n⚠️ 以下规则未能无损合并，请核对：${skipped.join('、')}';
      SmartDialog.showToast(
        '已合并共享过滤规则：关键词更新 ${res.patterns} 组 / '
        '直播词 ${res.liveWords} 个 / 弹幕词 ${res.danmakuWords} 个 / '
        '标签 ${res.tags} 个 / SC 阈值 ${res.scPrice} 元 / '
        '开关与阈值 ${res.switches} 项'
        '$skippedTip',
      );
    } catch (e) {
      SmartDialog.showToast('恢复失败: $e');
    }
  }
}
