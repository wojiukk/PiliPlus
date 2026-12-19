import 'dart:convert';
import 'dart:typed_data';

import 'package:PiliPlus/models/model_owner.dart';
import 'package:PiliPlus/models/user/danmaku_rule_adapter.dart';
import 'package:PiliPlus/models/user/info.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/account_adapter.dart';
import 'package:PiliPlus/utils/accounts/account_type_adapter.dart';
import 'package:PiliPlus/utils/accounts/cookie_jar_adapter.dart';
import 'package:PiliPlus/utils/global_data.dart';
import 'package:PiliPlus/utils/path_utils.dart';
import 'package:PiliPlus/utils/set_int_adapter.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/utils.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as path;

abstract final class GStorage {
  static late final Box<UserInfoData> userInfo;
  static late final Box<dynamic> historyWord;
  static late final Box<dynamic> localCache;
  static late final Box<dynamic> setting;
  static late final Box<dynamic> video;
  static late final Box<int> watchProgress;
  static late final Box<Uint8List>? reply;

  static Future<void> init() async {
    Hive.init(path.join(appSupportDirPath, 'hive'));
    regAdapter();

    await Future.wait([
      // 登录用户信息
      Hive.openBox<UserInfoData>(
        'userInfo',
        compactionStrategy: (int entries, int deletedEntries) {
          return deletedEntries > 2;
        },
      ).then((res) => userInfo = res),
      // 本地缓存
      Hive.openBox(
        'localCache',
        compactionStrategy: (int entries, int deletedEntries) {
          return deletedEntries > 4;
        },
      ).then((res) => localCache = res),
      // 设置
      Hive.openBox('setting').then((res) => setting = res),
      // 搜索历史
      Hive.openBox(
        'historyWord',
        compactionStrategy: (int entries, int deletedEntries) {
          return deletedEntries > 10;
        },
      ).then((res) => historyWord = res),
      // 视频设置
      Hive.openBox('video').then((res) => video = res),
      Accounts.init(),
      Hive.openBox<int>(
        'watchProgress',
        keyComparator: _intStrDescKeyComparator,
        compactionStrategy: (entries, deletedEntries) {
          return deletedEntries > 4;
        },
      ).then((res) => watchProgress = res),
    ]);

    if (Pref.saveReply) {
      reply = await Hive.openBox<Uint8List>(
        'reply',
        keyComparator: _intStrDescKeyComparator,
        compactionStrategy: (entries, deletedEntries) {
          return deletedEntries > 10;
        },
      );
    } else {
      reply = null;
    }
  }

  static String exportAllSettings() {
    return Utils.jsonEncoder.convert({
      setting.name: setting.toMap(),
      video.name: video.toMap(),
      // 黑名单在 localCache box 里，不随 setting 一起导出，这里单独带一份
      LocalCacheKey.blackMids: Pref.blackMids.toList(),
    });
  }

  static Future<void> importAllSettings(String data) =>
      importAllJsonSettings(jsonDecode(data));

  static Future<List<void>> importAllJsonSettings(
    Map<String, dynamic> map,
  ) {
    // 老备份（或别人的备份）里没有该键时保留本地黑名单，不清空
    if (map[LocalCacheKey.blackMids] case final List<dynamic> list) {
      final ids = Set<int>.from(list.whereType<int>());
      // 必须就地修改：GlobalData() 是单例，blackMids 在构造时已绑定这个 Set，
      // whereNotBlocked 全程读该引用；换成新 Set 会导致本次进程仍按旧名单过滤
      final set = GlobalData().blackMids
        ..clear()
        ..addAll(ids);
      Pref.blackMids = set;
    }
    return Future.wait([
      setting.clear().then((_) => setting.putAll(map[setting.name])),
      video.clear().then((_) => video.putAll(map[video.name])),
    ]);
  }

  /// 归共享过滤规则管理的键：不能随 WebDAV 本机设置一起覆盖。
  static const Set<String> _sharedFilterKeys = {
    SettingBoxKey.banWordForReply,
    SettingBoxKey.banWordForRecommend,
    SettingBoxKey.banWordForZone,
    SettingBoxKey.banUpNames,
    SettingBoxKey.banWordForDyn,
    SettingBoxKey.liveBlockKeywords,
    SettingBoxKey.danmakuBlockWords,
    SettingBoxKey.blockSearchTags,
    SettingBoxKey.superChatMinPrice,
    SettingBoxKey.blockSnowflakeUid,
    SettingBoxKey.applyFilterToRelatedVideos,
    SettingBoxKey.exemptFilterForFollowed,
    SettingBoxKey.antiGoodsDyn,
    SettingBoxKey.antiGoodsReply,
    SettingBoxKey.blockAtOnlyReply,
    SettingBoxKey.minDurationForRcmd,
    SettingBoxKey.minPlayForRcmd,
    SettingBoxKey.minLikeRatioForRecommend,
    SettingBoxKey.blockReplyAtCount,
    SettingBoxKey.blockReplyLevel,
  };

  /// WebDAV 连接凭据与路径：不进入任何备份文件。
  static const Set<String> _webdavCredentialKeys = {
    SettingBoxKey.webdavUri,
    SettingBoxKey.webdavUsername,
    SettingBoxKey.webdavPassword,
    SettingBoxKey.webdavDirectory,
  };

  static bool _isExcludedFromLocalSettings(String key) =>
      _sharedFilterKeys.contains(key) || _webdavCredentialKeys.contains(key);

  /// WebDAV 本机设置：只导出当前平台的界面、播放等本机选项。
  /// 共享过滤规则、黑名单、账号信息和 WebDAV 凭据不随本机设置备份。
  static String exportLocalSettings() {
    final localSetting = Map<String, dynamic>.from(setting.toMap())
      ..removeWhere((key, _) => _isExcludedFromLocalSettings(key));
    return Utils.jsonEncoder.convert({
      setting.name: localSetting,
      video.name: video.toMap(),
    });
  }

  /// 恢复 WebDAV 本机设置：只替换本机选项，保留当前共享过滤数据与凭据。
  /// 兼容旧版整包备份：其中的共享规则与 WebDAV 凭据会被忽略。
  static Future<void> importLocalSettings(String data) async {
    final decoded = jsonDecode(data);
    if (decoded is! Map) {
      throw const FormatException('本机设置备份格式不正确');
    }
    final map = Map<String, dynamic>.from(decoded);
    final rawSetting = map[setting.name];
    if (rawSetting is! Map) {
      throw const FormatException('备份里没有本机设置');
    }
    final incoming = Map<String, dynamic>.from(rawSetting)
      ..removeWhere((key, _) => _isExcludedFromLocalSettings(key));
    // 以当前设置为底保留共享项和凭据，再把不属于本机项的键替换成备份内容。
    final next = Map<String, dynamic>.from(setting.toMap())
      ..removeWhere((key, _) => !_isExcludedFromLocalSettings(key))
      ..addAll(incoming);
    await setting.clear();
    await setting.putAll(next);
    final rawVideo = map[video.name];
    if (rawVideo is Map) {
      await video.clear();
      await video.putAll(Map<String, dynamic>.from(rawVideo));
    }
  }

  /// 仅导出黑名单（WebDAV 单独同步用，不含设置）。
  /// 传入 [ids] 时导出合并后的名单，否则导出本地当前名单。
  static String exportBlacklist([Iterable<int>? ids]) =>
      Utils.jsonEncoder.convert({
        LocalCacheKey.blackMids: (ids ?? Pref.blackMids).toList(),
      });

  /// 解析黑名单备份，返回其中的 mid 集合；格式不对时返回空集合
  static Set<int> parseBlacklist(String data) {
    final map = jsonDecode(data);
    if (map is Map) {
      if (map[LocalCacheKey.blackMids] case final List<dynamic> list) {
        return Set<int>.from(list.whereType<int>());
      }
    }
    return <int>{};
  }

  /// 合并黑名单（本地 ∪ [ids]），返回合并后的总人数
  static int mergeBlacklist(Set<int> ids) {
    final set = GlobalData().blackMids..addAll(ids);
    Pref.blackMids = set;
    return set.length;
  }

  /// 解析旧版独立标签黑名单备份，返回原始文本；格式不对时返回空字符串。
  /// 仅用于恢复共享规则时兼容旧文件 `piliplus_block_tags.json`。
  static String parseBlockTags(String data) {
    final map = jsonDecode(data);
    if (map is Map) {
      if (map[SettingBoxKey.blockSearchTags] case final String tags) {
        return tags;
      }
      if (map[SettingBoxKey.blockSearchTags] case final List<dynamic> list) {
        return list.whereType<String>().join('\n');
      }
    }
    return '';
  }

  /// ===== 过滤规则同步（只含关键词/标签/SC，不含播放与界面设置）=====

  static const String _filterRulesKey = 'filterRules';
  static const String _filterRulesVersionKey = 'version';
  static const int _filterRulesVersion = 3;

  /// 当前共享过滤规则快照：关键词/标签/开关/阈值，不含本机界面与播放设置。
  static Map<String, dynamic> _localFilterRules() => {
    // —— 关键词 ——
    SettingBoxKey.banWordForReply: Pref.banWordForReply,
    SettingBoxKey.banWordForRecommend: Pref.banWordForRecommend,
    SettingBoxKey.banWordForZone: Pref.banWordForZone,
    SettingBoxKey.banUpNames: Pref.banUpNames,
    SettingBoxKey.banWordForDyn: Pref.banWordForDyn,
    SettingBoxKey.liveBlockKeywords: Pref.liveBlockKeywordsRaw,
    SettingBoxKey.danmakuBlockWords: Pref.danmakuBlockWordsRaw,
    SettingBoxKey.blockSearchTags: Pref.blockSearchTagsRaw,
    SettingBoxKey.superChatMinPrice: Pref.superChatMinPrice,
    // —— 屏蔽开关 ——
    SettingBoxKey.blockSnowflakeUid: Pref.blockSnowflakeUid,
    SettingBoxKey.applyFilterToRelatedVideos: Pref.applyFilterToRelatedVideos,
    SettingBoxKey.exemptFilterForFollowed: Pref.exemptFilterForFollowed,
    SettingBoxKey.antiGoodsDyn: Pref.antiGoodsDyn,
    SettingBoxKey.antiGoodsReply: Pref.antiGoodsReply,
    SettingBoxKey.blockAtOnlyReply: Pref.blockAtOnlyReply,
    // —— 阈值 ——
    SettingBoxKey.minDurationForRcmd: Pref.minDurationForRcmd,
    SettingBoxKey.minPlayForRcmd: Pref.minPlayForRcmd,
    SettingBoxKey.minLikeRatioForRecommend: Pref.minLikeRatioForRecommend,
    SettingBoxKey.blockReplyAtCount: Pref.blockReplyAtCount,
    SettingBoxKey.blockReplyLevel: Pref.blockReplyLevel,
  };

  /// 导出共享过滤规则（包含标签黑名单，标签不再单独备份）。
  static String exportFilterRules() => Utils.jsonEncoder.convert({
    _filterRulesVersionKey: _filterRulesVersion,
    _filterRulesKey: _localFilterRules(),
  });

  /// 解析过滤规则备份；也兼容直接把键值放在顶层的文件
  static Map<String, dynamic> parseFilterRules(String data) {
    final map = jsonDecode(data);
    if (map is! Map) return const {};
    final rules = map[_filterRulesKey] ?? map;
    if (rules is! Map) return const {};
    return Map<String, dynamic>.from(rules);
  }

  /// 是否需要兼容旧版独立标签文件。
  /// 版本 3 起标签只认共享规则自身；版本 2 及更早或顶层裸 map 才读取旧标签文件。
  static bool isLegacyFilterRulesBackup(String data) {
    try {
      final map = jsonDecode(data);
      if (map is! Map) return false;
      if (map[_filterRulesKey] is! Map) return true;
      final version = map[_filterRulesVersionKey];
      return version is! num || version.toInt() < _filterRulesVersion;
    } catch (_) {
      return false;
    }
  }

  static Iterable<String> _splitWords(String value) => value
      .split(RegExp(r'[,，\n\r|、]'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty);

  static bool _isValidPattern(String pattern) {
    if (pattern.isEmpty) return true;
    try {
      RegExp(pattern);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 不带括号分组的正则才能安全按 | 拆分合并：
  /// `原神|崩坏`、`\[大笑\]|\[狗头\]` 都行（转义竖线拆开后拼回是原样）。
  /// 带分组的（`(原神|崩坏)3`）拆分点不在顶层，拼回去可能改含义，这类不做拆分。
  static bool _canSplitMerge(String pattern) =>
      !pattern.contains('(') && !pattern.contains(')');

  /// 正则规则合并。返回 [skipped] = 合并没能无损完成，调用方要提示用户核对。
  ///
  /// 三种情况：
  /// 1. 两侧都是纯词表 → 按 | 拆开去重求并集（真正无损）
  /// 2. 任一侧含分组 → **不做并集，按备份覆盖**。
  ///    正则无法可靠求并集（`contains` 不等于"语义已覆盖"：`(原神|崩坏)` 包含
  ///    子串"原神"，但匹配行为不等于单独的 `原神`），覆盖是幂等的、也不会越并越长。
  ///    覆盖会把本地独有的词冲掉，这种要置 [skipped] 让用户核对
  /// 3. 远端内容编译不过 → 保留本地并置 [skipped]，不能假装合并成功
  static ({String text, bool skipped}) _mergePattern(String local, String remote) {
    final remoteText = remote.trim();
    if (remoteText.isEmpty) return (text: local, skipped: false);

    if (local.trim().isEmpty) {
      final ok = _isValidPattern(remoteText);
      return (text: ok ? remoteText : local, skipped: !ok);
    }

    if (_canSplitMerge(local) && _canSplitMerge(remoteText)) {
      final seen = <String>{};
      final parts = <String>[];
      for (final raw in [...local.split('|'), ...remoteText.split('|')]) {
        final part = raw.trim();
        if (part.isEmpty) continue;
        if (seen.add(part.toLowerCase())) parts.add(part);
      }
      final merged = parts.join('|');
      return _isValidPattern(merged)
          ? (text: merged, skipped: false)
          : (text: local, skipped: true);
    }

    // 含分组：按备份覆盖
    if (!_isValidPattern(remoteText)) return (text: local, skipped: true);
    // 本地有、远端没有的片段会被冲掉，这种情况要提示
    final lost = _splitWords(local)
        .where((w) => !remoteText.contains(w))
        .toList();
    return (text: remoteText, skipped: lost.isNotEmpty);
  }

  /// 关键词/标签按小写去重，保留用户原本写法
  static List<String> _mergeWords(String local, String remote) {
    final seen = <String>{};
    final list = <String>[];
    for (final word in [..._splitWords(local), ..._splitWords(remote)]) {
      if (seen.add(word.toLowerCase())) list.add(word);
    }
    return list;
  }

  /// 合并过滤规则（并集），返回合并后的统计供提示用
  static ({
    int patterns,
    int liveWords,
    int danmakuWords,
    int tags,
    int scPrice,
    int switches,
    List<String> skippedPatterns,
  })
  mergeFilterRules(Map<String, dynamic> remote) {
    String remoteText(String key) {
      final value = remote[key];
      return value is String ? value : '';
    }

    var patterns = 0;
    final skippedPatterns = <String>[];
    void mergePatternKey(String key, String local, String label) {
      final res = _mergePattern(local, remoteText(key));
      if (res.text != local) {
        setting.put(key, res.text);
        patterns++;
      } else if (res.skipped) {
        skippedPatterns.add(label);
      }
    }

    mergePatternKey(SettingBoxKey.banWordForReply, Pref.banWordForReply, '评论');
    mergePatternKey(
      SettingBoxKey.banWordForRecommend,
      Pref.banWordForRecommend,
      '标题',
    );
    mergePatternKey(SettingBoxKey.banWordForZone, Pref.banWordForZone, '分区');
    mergePatternKey(SettingBoxKey.banUpNames, Pref.banUpNames, 'UP名');
    mergePatternKey(SettingBoxKey.banWordForDyn, Pref.banWordForDyn, '动态');

    final liveWords = _mergeWords(
      Pref.liveBlockKeywordsRaw,
      remoteText(SettingBoxKey.liveBlockKeywords),
    );
    Pref.liveBlockKeywords = liveWords.toSet();

    final danmakuWords = _mergeWords(
      Pref.danmakuBlockWordsRaw,
      remoteText(SettingBoxKey.danmakuBlockWords),
    );
    Pref.danmakuBlockWords = danmakuWords.toSet();

    final tags = _mergeWords(
      Pref.blockSearchTagsRaw,
      remoteText(SettingBoxKey.blockSearchTags),
    );
    Pref.blockSearchTags = tags.toSet();

    // 开关与阈值：直接采用备份里的值。
    // 这类值没有"并集"可言——取更严或取更宽都会让两台设备互相拉扯，
    // 最后既不是这台也不是那台，反而更难预期。
    var switches = 0;
    for (final key in const [
      SettingBoxKey.blockSnowflakeUid,
      SettingBoxKey.applyFilterToRelatedVideos,
      SettingBoxKey.exemptFilterForFollowed,
      SettingBoxKey.antiGoodsDyn,
      SettingBoxKey.antiGoodsReply,
      SettingBoxKey.blockAtOnlyReply,
      SettingBoxKey.minDurationForRcmd,
      SettingBoxKey.minPlayForRcmd,
      SettingBoxKey.minLikeRatioForRecommend,
      SettingBoxKey.blockReplyAtCount,
      SettingBoxKey.blockReplyLevel,
    ]) {
      if (!remote.containsKey(key)) continue;
      final value = remote[key];
      if (value == null || value is bool || value is num) {
        setting.put(key, value);
        switches++;
      }
    }

    // 金额阈值取两者较大值：屏蔽得更彻底（想反向合并可改成 min）
    var scPrice = Pref.superChatMinPrice;
    final remotePrice = remote[SettingBoxKey.superChatMinPrice];
    if (remotePrice is num) {
      final value = remotePrice.toInt();
      if (value > scPrice) {
        scPrice = value;
        setting.put(SettingBoxKey.superChatMinPrice, value);
      }
    }

    return (
      patterns: patterns,
      liveWords: liveWords.length,
      danmakuWords: danmakuWords.length,
      tags: tags.length,
      scPrice: scPrice,
      switches: switches,
      skippedPatterns: skippedPatterns,
    );
  }

  /// 备份共享过滤规则前，先与远端已有备份合并，避免多设备备份时互相覆盖词库。
  ///
  /// - 正则、弹幕词、标签：并入远端已有内容并去重；
  /// - 开关与阈值：以本次本机快照为准；SC 金额沿用恢复策略取较大值；
  /// - 含括号分组的正则无法无损合并时，以本机为准并在 [skippedPatterns] 提示。
  /// - 返回的 [data] 即写入远端的新完整备份。
  static ({String data, List<String> skippedPatterns})
  mergeFilterRulesForBackup(String? remoteData) {
    final remote = remoteData == null || remoteData.trim().isEmpty
        ? const <String, dynamic>{}
        : parseFilterRules(remoteData);
    if (remote.isEmpty) {
      return (data: exportFilterRules(), skippedPatterns: const <String>[]);
    }

    final local = _localFilterRules();
    String textOf(Map<String, dynamic> source, String key) {
      final value = source[key];
      return value is String ? value : '';
    }

    final merged = <String, dynamic>{};
    final skippedPatterns = <String>[];
    void mergePatternKey(String key, String label) {
      // _mergePattern 的第二个参数是"新的备份侧"，这里就是本机当前规则。
      final res = _mergePattern(textOf(remote, key), textOf(local, key));
      merged[key] = res.text;
      if (res.skipped) skippedPatterns.add(label);
    }

    mergePatternKey(SettingBoxKey.banWordForReply, '评论');
    mergePatternKey(SettingBoxKey.banWordForRecommend, '标题');
    mergePatternKey(SettingBoxKey.banWordForZone, '分区');
    mergePatternKey(SettingBoxKey.banUpNames, 'UP名');
    mergePatternKey(SettingBoxKey.banWordForDyn, '动态');

    for (final key in const [
      SettingBoxKey.liveBlockKeywords,
      SettingBoxKey.danmakuBlockWords,
      SettingBoxKey.blockSearchTags,
    ]) {
      merged[key] = _mergeWords(
        textOf(remote, key),
        textOf(local, key),
      ).join('\n');
    }

    // 开关与阈值取本机当前值；本机快照总是包含这些键。
    for (final key in const [
      SettingBoxKey.blockSnowflakeUid,
      SettingBoxKey.applyFilterToRelatedVideos,
      SettingBoxKey.exemptFilterForFollowed,
      SettingBoxKey.antiGoodsDyn,
      SettingBoxKey.antiGoodsReply,
      SettingBoxKey.blockAtOnlyReply,
      SettingBoxKey.minDurationForRcmd,
      SettingBoxKey.minPlayForRcmd,
      SettingBoxKey.minLikeRatioForRecommend,
      SettingBoxKey.blockReplyAtCount,
      SettingBoxKey.blockReplyLevel,
    ]) {
      final value = local[key];
      if (value != null) {
        merged[key] = value;
      } else if (remote.containsKey(key)) {
        merged[key] = remote[key];
      }
    }

    // SC 金额与恢复时保持一致：取两侧较大值，避免合并后放宽过滤。
    final localPrice = local[SettingBoxKey.superChatMinPrice];
    final remotePrice = remote[SettingBoxKey.superChatMinPrice];
    final localSc = localPrice is num ? localPrice.toInt() : 0;
    final remoteSc = remotePrice is num ? remotePrice.toInt() : 0;
    merged[SettingBoxKey.superChatMinPrice] = localSc > remoteSc
        ? localSc
        : remoteSc;

    return (
      data: Utils.jsonEncoder.convert({
        _filterRulesVersionKey: _filterRulesVersion,
        _filterRulesKey: merged,
      }),
      skippedPatterns: skippedPatterns,
    );
  }

  static void regAdapter() {
    Hive
      ..registerAdapter(OwnerAdapter())
      ..registerAdapter(UserInfoDataAdapter())
      ..registerAdapter(LevelInfoAdapter())
      ..registerAdapter(BiliCookieJarAdapter())
      ..registerAdapter(LoginAccountAdapter())
      ..registerAdapter(AccountTypeAdapter())
      ..registerAdapter(SetIntAdapter())
      ..registerAdapter(RuleFilterAdapter());
  }

  static Future<List<void>> compact() {
    return Future.wait([
      userInfo.compact(),
      historyWord.compact(),
      localCache.compact(),
      setting.compact(),
      video.compact(),
      Accounts.account.compact(),
      watchProgress.compact(),
      ?reply?.compact(),
    ]);
  }

  static Future<List<void>> close() {
    return Future.wait([
      userInfo.close(),
      historyWord.close(),
      localCache.close(),
      setting.close(),
      video.close(),
      Accounts.account.close(),
      watchProgress.close(),
      ?reply?.close(),
    ]);
  }

  static Future<List<void>> clear() {
    return Future.wait([
      userInfo.clear(),
      historyWord.clear(),
      localCache.clear(),
      setting.clear(),
      video.clear(),
      Accounts.clear(),
      watchProgress.clear(),
      ?reply?.clear(),
    ]);
  }

  static int _intStrDescKeyComparator(dynamic k1, dynamic k2) {
    if (k1 is int) {
      if (k2 is int) {
        return k2.compareTo(k1);
      } else {
        return -1;
      }
    } else if (k2 is String) {
      final lenCompare = k2.length.compareTo((k1 as String).length);
      if (lenCompare == 0) {
        return k2.compareTo(k1);
      } else {
        return lenCompare;
      }
    } else {
      return 1;
    }
  }
}
