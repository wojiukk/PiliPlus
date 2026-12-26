import 'dart:convert';

import 'package:PiliPlus/common/constants.dart';
import 'package:PiliPlus/common/widgets/pair.dart';
import 'package:PiliPlus/grpc/reply.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models/dynamics/result.dart';
import 'package:PiliPlus/utils/device_utils.dart';
import 'package:PiliPlus/utils/recommend_filter.dart';
import 'package:PiliPlus/utils/runtime_refresh.dart';
import 'package:PiliPlus/utils/storage.dart';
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

  /// 写入远端备份。
  /// 不依赖“写临时文件再 MOVE 覆盖”：坚果云等 WebDAV 对覆盖已有目标的
  /// MOVE 可能返回 409，导致只留下 .tmp、正式备份没更新。
  Future<void> _writeBackup(
    webdav.Client client,
    String path,
    String data,
  ) async {
    final bytes = utf8.encode(data);
    try {
      // 直接 PUT 覆盖正式文件。
      await client.write(path, bytes);
    } catch (_) {
      // 个别服务不允许直接覆盖时，退回“先删后写”的原方案。
      try {
        await client.remove(path);
      } catch (_) {}
      await client.write(path, bytes);
    }
    // 清理旧版“临时文件 + MOVE”方案遗留的本平台临时文件。
    try {
      await client.remove('$path.${DeviceUtils.platformName}.tmp');
    } catch (_) {}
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

  Future<void> backup() async {
    // Keep the payload bound to the same settings snapshot as the connection.
    final config = _getConfig();
    final data = GStorage.exportAllSettings();
    final webdav.Client client;
    try {
      client = await _connect(config);
    } catch (e) {
      SmartDialog.showToast('备份失败，请检查配置: $e');
      return;
    }
    try {
      final path = '${config.directory}/${_getFileName()}';
      try {
        await client.remove(path);
      } catch (_) {}
      await client.write(path, utf8.encode(data));
      SmartDialog.showToast('备份成功');
    } catch (e) {
      SmartDialog.showToast('备份失败: $e');
    }
  }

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
      await GStorage.importAllSettings(utf8.decode(data));
      // 整包恢复会改掉关键词/黑名单/白名单，内存里的静态状态要重读一遍
      refreshFilterState();
      SmartDialog.showToast('恢复成功，过滤规则已即时生效');
    } catch (e) {
      SmartDialog.showToast('恢复失败: $e');
    }
  }

  /// 黑名单单独同步：固定文件名，三平台通用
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
      // 先读取远端已有名单，与本地取并集并同步回本地，避免用较小的一份覆盖另一端。
      // 读取失败会直接抛错，不会继续写远端。
      final remote = await _readBackupOrNull(client, config.directory, path);
      final remoteIds = remote == null
          ? <int>{}
          : GStorage.parseBlacklist(remote);
      final before = Pref.blackMids.length;
      final total = GStorage.mergeBlacklist(remoteIds);
      await _writeBackup(client, path, GStorage.exportBlacklist());
      final added = total - before;
      SmartDialog.showToast(
        added > 0
            ? '已合并并备份黑名单：远端新增 $added 人 / 共 $total 人'
            : '已合并备份黑名单，共 $total 人',
      );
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
      // 把合并后的完整名单回写远端，其他设备下次恢复才能拿到全部。
      var synced = true;
      try {
        await _writeBackup(client, path, GStorage.exportBlacklist());
      } catch (_) {
        synced = false;
      }
      SmartDialog.showToast(
        '已合并：备份 ${ids.length} 人 / 新增 ${total - before} 人 / 共 $total 人'
        '${synced ? '（已回写远端）' : '（本地已合并，远端回写失败）'}',
      );
    } catch (e) {
      SmartDialog.showToast('恢复失败: $e');
    }
  }

  /// 搜索标签黑名单单独同步：固定文件名，三平台通用
  static const String _blockTagsFileName = 'piliplus_block_tags.json';

  Future<void> backupBlockTags() async {
    final config = _getConfig();
    final webdav.Client client;
    try {
      client = await _connect(config);
    } catch (e) {
      SmartDialog.showToast('备份失败，请检查配置: $e');
      return;
    }
    try {
      final path = '${config.directory}/$_blockTagsFileName';
      try {
        await client.remove(path);
      } catch (_) {}
      await client.write(path, utf8.encode(GStorage.exportBlockTags()));
      SmartDialog.showToast('已备份标签黑名单');
    } catch (e) {
      SmartDialog.showToast('备份失败: $e');
    }
  }

  Future<void> restoreBlockTags() async {
    final config = _getConfig();
    final webdav.Client client;
    try {
      client = await _connect(config);
    } catch (e) {
      SmartDialog.showToast('恢复失败，请检查配置: $e');
      return;
    }
    try {
      final path = '${config.directory}/$_blockTagsFileName';
      final data = await client.read(path);
      final raw = GStorage.parseBlockTags(utf8.decode(data));
      if (raw.trim().isEmpty) {
        SmartDialog.showToast('备份里没有标签黑名单');
        return;
      }
      final total = GStorage.mergeBlockTags(raw);
      SmartDialog.showToast('已合并标签，共 $total 个');
    } catch (e) {
      SmartDialog.showToast('恢复失败: $e');
    }
  }

  /// 过滤规则单独同步：评论/标题/分区/动态关键词、直播弹幕词、SC 阈值、标签黑名单
  /// 只做并集合并，完全不碰播放设置与界面设置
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
      try {
        await client.remove(path);
      } catch (_) {}
      await client.write(path, utf8.encode(GStorage.exportFilterRules()));
      SmartDialog.showToast('已备份过滤规则');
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
      final rules = GStorage.parseFilterRules(utf8.decode(data));
      if (rules.isEmpty) {
        SmartDialog.showToast('备份里没有过滤规则');
        return;
      }
      final res = GStorage.mergeFilterRules(rules);
      // 关键词/开关/阈值都是启动时读进静态字段的，这里统一刷新一次
      refreshFilterState();
      final skipped = res.skippedPatterns;
      final skippedTip = skipped.isEmpty
          ? ''
          : '\n⚠️ 这几条规则没能无损合并，请核对：${skipped.join('、')}';
      SmartDialog.showToast(
        '已合并过滤规则：关键词更新 ${res.patterns} 组 / '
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
