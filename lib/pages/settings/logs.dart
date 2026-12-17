import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:m3x_ui/m3x_ui.dart' show SliverPageScaffold;
import '../../engine.dart';
import '../support/elements.dart';

class LogsPage extends StatefulWidget {
  final bool embedded;
  final VoidCallback? onBack;

  const LogsPage({
    super.key,
    this.embedded = false,
    this.onBack,
  });

  @override
  LogsPageState createState() => LogsPageState();
}

class LogsPageState extends State<LogsPage> {
  List recentTitles = [];

  @override
  Widget build(BuildContext context) {
    final cards = Cards(context: context);
    return Consumer<AIEngine>(builder: (context, engine, child) {
      return SliverPageScaffold(
        title: engine.dict
            .value(engine.analytics ? "logs_with_analytics" : "logs_no_analytics"),
        embedded: widget.embedded,
        showBackButton:
            widget.embedded ? false : (widget.onBack != null ? true : null),
        onBack: widget.onBack,
        bottomSpacing: 40,
        children: [
          Category.settings(
            title: engine.dict.value("analytics_title"),
            context: context,
          ),
          cards.cardGroup([
            CardContents.turn(
              title: engine.dict.value("analytics"),
              subtitle: engine.dict.value("analytics_desc"),
              action: () {
                if (engine.analytics) {
                  engine.stopAnalytics();
                } else {
                  engine.startAnalytics();
                }
                setState(() {
                  engine.analytics = !engine.analytics;
                });
              },
              switcher: (value) {
                if (engine.analytics) {
                  engine.stopAnalytics();
                } else {
                  engine.startAnalytics();
                }
                setState(() {
                  engine.analytics = !engine.analytics;
                });
              },
              value: engine.analytics,
            ),
          ]),
          Category.settings(
            title: engine.dict.value("logs_no_analytics"),
            context: context,
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: engine.logs.map((message) {
              return Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: 2,
                  horizontal: 16,
                ),
                child: SelectableText(
                  "${DateTime.fromMillisecondsSinceEpoch(message["time"] as int).toIso8601String().replaceAll("T", " ").split(".")[0]} - ${message["thread"]} ${message["type"]}: ${message["message"]}",
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12.5,
                    color: message["type"] == "error"
                        ? Theme.of(context).colorScheme.error
                        : message["type"] == "warning"
                            ? Theme.of(context).colorScheme.error.withGreen(255)
                            : null,
                  ),
                ),
              );
            }).toList().reversed.toList(),
          ),
          text.info(
            title: engine.dict.value(
              engine.analytics ? "logs_info_analytics" : "logs_info_local",
            ),
            subtitle: "",
            action: () {},
            context: context,
          ),
        ],
      );
    });
  }
}
