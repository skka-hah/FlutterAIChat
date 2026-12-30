import 'package:ai_chat/constants/route_constant.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/widgets/settings/settings_row.dart';
import 'package:ai_chat/widgets/settings/settings_summary_group.dart';
import 'package:flutter/material.dart';

/// Diagnostics available from the debug settings entry.
class DebugHubPage extends StatelessWidget {
  const DebugHubPage({super.key});

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    return Scaffold(
      appBar: AppBar(title: const Text('调试中心')),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: EdgeInsets.all(gap.lg),
              children: [
                SettingsSummaryGroup(
                  title: '界面预览',
                  children: [
                    for (final (icon, title, detail, route) in const [
                      (
                        Icons.animation_outlined,
                        '组件与动效调试',
                        '试用待办手势、组件状态和减动效果',
                        RouteConstant.componentMotionDebugPage
                      ),
                      (
                        Icons.article_outlined,
                        '文档排版调试',
                        '对比字体与 Markdown 排版',
                        RouteConstant.layoutDebugPage
                      ),
                      (
                        Icons.web_outlined,
                        'WebView 回放',
                        '回放本地 HTML 或 SVG 文件',
                        RouteConstant.webviewDebugPage
                      ),
                    ])
                      SettingsRow(
                        leading: Icon(icon),
                        title: title,
                        subtitle: detail,
                        trailing: const SizedBox.shrink(),
                        onTap: () => Navigator.pushNamed(context, route),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
