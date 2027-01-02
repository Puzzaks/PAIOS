import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:m3x_ui/m3x_ui.dart' show SliverPageScaffold;
import 'package:url_launcher/url_launcher.dart';
import '../../engine.dart';
import '../support/elements.dart';

/// Settings page presenting categorized external documentation, community, and project links from `ResourceRepository`.
class SettingsResources extends StatefulWidget {
  final bool embedded;
  final VoidCallback? onBack;

  const SettingsResources({
    super.key,
    this.embedded = false,
    this.onBack,
  });

  @override
  SettingsResourcesState createState() => SettingsResourcesState();
}

class SettingsResourcesState extends State<SettingsResources> {
  @override
  Widget build(BuildContext context) {
    final cards = Cards(context: context);
    return Consumer<AIEngine>(builder: (context, engine, child) {
      return SliverPageScaffold(
        title: engine.dict.value("settings_resources"),
        embedded: widget.embedded,
        showBackButton:
            widget.embedded ? false : (widget.onBack != null ? true : null),
        onBack: widget.onBack,
        bottomSpacing: 40,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: engine.resourceData.grouped.keys.toList().map((collection) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Category.settings(
                    title: engine.dict.value(collection),
                    context: context,
                  ),
                  cards.cardGroup(
                    engine.resourceData.grouped[collection]!.map((resource) {
                      return CardContents.tap(
                        title: engine.resourceData
                            .getResourceDisplayName(resource, engine.dict),
                        subtitle: (resource["value"] ?? "")
                            .toString()
                            .replaceFirst(RegExp(r'^https?://'), '')
                            .split('/')[0],
                        action: () async {
                          await launchUrl(
                            Uri.parse(resource["value"] ?? ""),
                            mode: LaunchMode.externalApplication,
                          );
                        },
                      );
                    }).toList().cast<Widget>(),
                  ),
                ],
              );
            }).toList(),
          ),
          text.info(
            title: engine.dict.value("settings_info").replaceAll(
                  "%year%",
                  DateFormat('yyyy').format(DateTime.now()),
                ),
            context: context,
            subtitle: engine.dict.value("gh_repo"),
            action: () async {
              await launchUrl(
                Uri.parse(engine.config.githubRepoUrl),
                mode: LaunchMode.externalApplication,
              );
            },
          ),
        ],
      );
    });
  }
}
