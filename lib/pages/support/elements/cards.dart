import 'package:flutter/material.dart';

/// Legacy Material 3 grouped-card container preserving backwards-compatible `Cards(context: ...)` API.
class Cards {
  double cardMarginV = 2;
  double cardMarginH = 15;
  Radius cardROuter = const Radius.circular(20);
  Radius cardRInner = const Radius.circular(5);
  Map<String, double> cardMargins = {"h": 15, "v": 2};
  late BuildContext context;

  double cardElevation = 3;

  Cards._internal(this.context);
  factory Cards({required BuildContext context}) {
    return Cards._internal(context);
  }

  Color tintColor(context) {
    return Theme.of(context).colorScheme.primary;
  }

  Color cardColor(context) {
    return Theme.of(context).colorScheme.surfaceContainer;
  }

  /// Wraps `cards` into a visually joined vertical stack with large outer corners and tight inner radii.
  Widget cardGroup(List<Widget> cards) {
    switch (cards.length) {
      case 0:
        return const SizedBox.shrink();
      case 1:
        return Card(
          clipBehavior: Clip.hardEdge,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(cardROuter),
          ),
          surfaceTintColor: tintColor(context),
          color: cardColor(context),
          elevation: cardElevation,
          margin: EdgeInsets.symmetric(
            horizontal: cardMarginH,
            vertical: cardMarginV,
          ),
          child: SizedBox(
            width: double.infinity,
            child: cards[0],
          ),
        );
      case 2:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Card(
              clipBehavior: Clip.hardEdge,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.only(
                  bottomRight: cardRInner,
                  topRight: cardROuter,
                  topLeft: cardROuter,
                  bottomLeft: cardRInner,
                ),
              ),
              surfaceTintColor: tintColor(context),
              color: cardColor(context),
              elevation: cardElevation,
              margin: EdgeInsets.symmetric(
                horizontal: cardMarginH,
                vertical: cardMarginV,
              ),
              child: cards[0],
            ),
            Card(
              clipBehavior: Clip.hardEdge,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.only(
                  bottomRight: cardROuter,
                  topRight: cardRInner,
                  topLeft: cardRInner,
                  bottomLeft: cardROuter,
                ),
              ),
              surfaceTintColor: tintColor(context),
              color: cardColor(context),
              elevation: cardElevation,
              margin: EdgeInsets.symmetric(
                horizontal: cardMarginH,
                vertical: cardMarginV,
              ),
              child: cards[1],
            ),
          ],
        );
      default:
        List<Widget> cardsOut = [];
        cardsOut.add(
          Card(
            clipBehavior: Clip.hardEdge,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.only(
                bottomRight: cardRInner,
                topRight: cardROuter,
                topLeft: cardROuter,
                bottomLeft: cardRInner,
              ),
            ),
            surfaceTintColor: tintColor(context),
            color: cardColor(context),
            elevation: cardElevation,
            margin: EdgeInsets.symmetric(
              horizontal: cardMarginH,
              vertical: cardMarginV,
            ),
            child: cards[0],
          ),
        );
        for (int i = 1; i < cards.length - 1; i++) {
          cardsOut.add(
            Card(
              clipBehavior: Clip.hardEdge,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.only(
                  bottomRight: cardRInner,
                  topRight: cardRInner,
                  topLeft: cardRInner,
                  bottomLeft: cardRInner,
                ),
              ),
              surfaceTintColor: tintColor(context),
              color: cardColor(context),
              elevation: cardElevation,
              margin: EdgeInsets.symmetric(
                horizontal: cardMarginH,
                vertical: cardMarginV,
              ),
              child: cards[i],
            ),
          );
        }
        cardsOut.add(
          Card(
            clipBehavior: Clip.hardEdge,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.only(
                bottomRight: cardROuter,
                topRight: cardRInner,
                topLeft: cardRInner,
                bottomLeft: cardROuter,
              ),
            ),
            surfaceTintColor: tintColor(context),
            color: cardColor(context),
            elevation: cardElevation,
            margin: EdgeInsets.symmetric(
              horizontal: cardMarginH,
              vertical: cardMarginV,
            ),
            child: cards[cards.length - 1],
          ),
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: cardsOut,
        );
    }
  }
}

/// Legacy section header builder for settings and list categories.
class Category {
  static Widget settings({
    required String title,
    required BuildContext context,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 20, left: 20, right: 20, bottom: 10),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.w500,
            ),
      ),
    );
  }
}
