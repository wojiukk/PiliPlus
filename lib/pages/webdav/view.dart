import 'package:PiliPlus/common/style.dart';
import 'package:PiliPlus/common/widgets/scaffold/simple_scaffold.dart';
import 'package:PiliPlus/common/widgets/view_insets_safe_area.dart';
import 'package:PiliPlus/common/widgets/view_safe_area.dart';
import 'package:PiliPlus/common/widgets/view_sliver_safe_area.dart';
import 'package:PiliPlus/pages/webdav/webdav.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:material_ui/material_ui.dart';

class WebDavSettingPage extends StatefulWidget {
  const WebDavSettingPage({
    super.key,
    this.showAppBar = true,
  });

  final bool showAppBar;

  @override
  State<WebDavSettingPage> createState() => _WebDavSettingPageState();
}

class _WebDavSettingPageState extends State<WebDavSettingPage> {
  final _uriCtr = TextEditingController(text: Pref.webdavUri);
  final _usernameCtr = TextEditingController(text: Pref.webdavUsername);
  final _passwordCtr = TextEditingController(text: Pref.webdavPassword);
  final _directoryCtr = TextEditingController(text: Pref.webdavDirectory);
  bool _obscureText = true;

  @override
  void dispose() {
    _uriCtr.dispose();
    _usernameCtr.dispose();
    _passwordCtr.dispose();
    _directoryCtr.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final showAppBar = widget.showAppBar;
    return SimpleScaffold(
      appBar: showAppBar ? AppBar(title: const Text('WebDAV 设置')) : null,
      body: ViewInsetsSafeArea(
        child: CustomScrollView(
          slivers: [
            ViewSliverSafeArea.bottom(
              minTop: 20,
              minLeft: 20,
              minRight: 20,
              left: showAppBar,
              right: showAppBar,
              sliver: SliverList.list(
                children: [
                  TextField(
                    controller: _uriCtr,
                    decoration: const InputDecoration(
                      labelText: '地址',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 20),
                  TextField(
                    controller: _usernameCtr,
                    decoration: const InputDecoration(
                      labelText: '用户',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 20),
                  TextField(
                    controller: _passwordCtr,
                    autofillHints: const [AutofillHints.password],
                    decoration: InputDecoration(
                      labelText: '密码',
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        onPressed: () =>
                            setState(() => _obscureText = !_obscureText),
                        icon: _obscureText
                            ? const Icon(Icons.visibility)
                            : const Icon(Icons.visibility_off),
                      ),
                    ),
                    obscureText: _obscureText,
                  ),
                  const SizedBox(height: 20),
                  TextField(
                    controller: _directoryCtr,
                    decoration: const InputDecoration(
                      labelText: '路径',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.tonal(
                          style: FilledButton.styleFrom(
                            shape: const RoundedRectangleBorder(
                              borderRadius: Style.mdRadius,
                            ),
                          ),
                          onPressed: WebDav().backup,
                          child: const Text('备份本机设置'),
                        ),
                      ),
                      const SizedBox(width: 20),
                      Expanded(
                        child: FilledButton.tonal(
                          style: FilledButton.styleFrom(
                            shape: const RoundedRectangleBorder(
                              borderRadius: Style.mdRadius,
                            ),
                          ),
                          onPressed: WebDav().restore,
                          child: const Text('恢复本机设置'),
                        ),
                      ),
                    ],
                  ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.tonal(
                        style: FilledButton.styleFrom(
                          shape: const RoundedRectangleBorder(
                            borderRadius: Style.mdRadius,
                          ),
                        ),
                        onPressed: WebDav().backupFilterRules,
                        child: const Text('备份共享规则'),
                      ),
                    ),
                    const SizedBox(width: 20),
                    Expanded(
                      child: FilledButton.tonal(
                        style: FilledButton.styleFrom(
                          shape: const RoundedRectangleBorder(
                            borderRadius: Style.mdRadius,
                          ),
                        ),
                        onPressed: WebDav().restoreFilterRules,
                        child: const Text('恢复共享规则'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.tonal(
                        style: FilledButton.styleFrom(
                          shape: const RoundedRectangleBorder(
                            borderRadius: Style.mdRadius,
                          ),
                        ),
                        onPressed: WebDav().backupBlacklist,
                        child: const Text('备份共享黑名单'),
                      ),
                    ),
                    const SizedBox(width: 20),
                    Expanded(
                      child: FilledButton.tonal(
                        style: FilledButton.styleFrom(
                          shape: const RoundedRectangleBorder(
                            borderRadius: Style.mdRadius,
                          ),
                        ),
                        onPressed: WebDav().restoreBlacklist,
                        child: const Text('恢复共享黑名单'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                const Text(
                  '本机设置：只保存窗口、界面、播放等本机选项，按平台分开（恢复时只读取本平台文件），不含 WebDAV 凭据、黑名单和共享过滤规则。\n'
                  '共享规则：评论/标题/分区/动态关键词、直播弹幕词、视频弹幕词、SC 金额、标签黑名单，以及屏蔽开关与阈值；所有平台共用一个文件。\n'
                  '共享规则备份：先读取远端已有规则并合并后再写回；关键词、标签与弹幕词按并集去重，开关和阈值以本机为准（SC 金额取较大值）。恢复时词库与标签并集，开关和阈值按备份覆盖（SC 金额取较大值）。\n'
                  '含括号分组或内容无效的正则不做并集：恢复时按备份覆盖并提示需核对的项；备份时保留本机规则并提示被替换的旧项。\n'
                  '共享黑名单：单独文件，备份和恢复都只做并集，不会删除已有名单。\n'
                  '注：旧版独立的「备份标签 / 恢复标签」入口已合并进共享规则；恢复旧版备份时仍会兼容读取 piliplus_block_tags.json，新版本共享规则不再读取旧标签文件。',
                  style: TextStyle(fontSize: 12),
                ),
                ],
              ),
            ),
          ],
        ),
      ),
      fab: ViewSafeArea.bottom(
        right: showAppBar,
        minRight: kFloatingActionButtonMargin,
        minBottom: kFloatingActionButtonMargin,
        child: ViewInsetsSafeArea(
          child: FloatingActionButton(
            child: const Icon(Icons.save),
            onPressed: () async {
              await GStorage.setting.putAll({
                SettingBoxKey.webdavUri: _uriCtr.text,
                SettingBoxKey.webdavUsername: _usernameCtr.text,
                SettingBoxKey.webdavPassword: _passwordCtr.text,
                SettingBoxKey.webdavDirectory: _directoryCtr.text,
              });
              if (_uriCtr.text.isEmpty) {
                return;
              }
              try {
                final res = await WebDav().init();
                if (res.first) {
                  SmartDialog.showToast('配置成功');
                } else {
                  SmartDialog.showToast('配置失败: ${res.second}');
                }
              } catch (e) {
                SmartDialog.showToast('配置失败: ${e.toString()}');
                return;
              }
            },
          ),
        ),
      ),
    );
  }
}
