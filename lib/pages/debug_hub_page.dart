import 'package:ai_chat/constants/route_constant.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/widgets/shared/app_page_scaffold.dart';
import 'package:ai_chat/widgets/shared/app_section_group.dart';
import 'package:ai_chat/widgets/shared/app_settings_row.dart';
import 'package:flutter/material.dart';

/// Diagnostics available from the debug settings entry.
class DebugHubPage extends StatelessWidget {
  const DebugHubPage({super.key});

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    return AppPageScaffold(
      title: '调试中心',
      headerStyle: AppPageHeaderStyle.nested,
      bodyPadding: EdgeInsets.zero,
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          gap.lg,
          AppPageScaffold.contentStartPadding(
            context,
            headerStyle: AppPageHeaderStyle.nested,
          ),
          gap.lg,
          gap.xl + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          AppSectionGroup(
            title: '界面预览',
            children: [
              for (final (title, detail, route) in const [
                (
                  '组件与动效调试',
                  '试用待办手势、组件状态和减动效果',
                  RouteConstant.componentMotionDebugPage
                ),
                (
                  '文档排版调试',
                  '对比字体与 Markdown 排版',
                  RouteConstant.layoutDebugPage
                ),
                (
                  'WebView 回放',
                  '回放本地 HTML 或 SVG 文件',
                  RouteConstant.webviewDebugPage
                ),
              ])
                AppSettingsRow(
                  title: title,
                  description: detail,
                  onTap: () => Navigator.pushNamed(context, route),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
