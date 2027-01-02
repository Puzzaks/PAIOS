import 'package:flutter/material.dart';
import 'package:m3x_ui/m3x_ui.dart' show M3xAdaptiveContentFrame;
import 'package:provider/provider.dart';
import 'package:geminilocal/pages/support/paios_motion_blur.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../engine.dart';
import '../../services/toast_service.dart';
import '../support/elements.dart';

/// Markdown editor for custom user prompts with unsaved-change `PopScope` guards, auto-titling, and deletion.
class PromptEditorPage extends StatefulWidget {
  final String promptId;
  const PromptEditorPage({super.key, required this.promptId});
  @override
  PromptEditorPageState createState() => PromptEditorPageState();
}

class PromptEditorPageState extends State<PromptEditorPage> {
  late TextEditingController contentController;
  late TextEditingController nameController;
  List recentTitles = [];
  bool _hasUnsavedChanges = false;
  bool _isInitialized = false;
  String _initialContent = "";

  @override
  void initState() {
    super.initState();
    contentController = TextEditingController();
    nameController = TextEditingController();

    // Retrieve initial data
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final engine = Provider.of<AIEngine>(context, listen: false);
      final initialContent = engine.promptData.getPromptContent(widget.promptId);
      _initialContent = initialContent;
      contentController.text = initialContent;
      nameController.text =
          engine.promptData.getPromptDisplayName(widget.promptId, engine.dict);
      _isInitialized = true;
    });
  }

  /// Prompts the user to confirm discarding unsaved prompt edits before popping the page.
  Future<bool> _confirmDiscardChanges(AIEngine engine) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(engine.dict.value("unsaved_changes_title")),
        content: Text(engine.dict.value("unsaved_changes_desc")),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(engine.dict.value("cancel")),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(engine.dict.value("discard")),
          ),
        ],
      ),
    );
    return result == true;
  }

  @override
  void dispose() {
    contentController.dispose();
    nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return PopScope(
        canPop: !_hasUnsavedChanges,
        onPopInvokedWithResult: (didPop, result) async {
          if (didPop) return;
          final engine = Provider.of<AIEngine>(context, listen: false);
          final shouldDiscard = await _confirmDiscardChanges(engine);
          if (!mounted) return;
          if (shouldDiscard) {
            setState(() {
              _hasUnsavedChanges = false;
            });
            if (context.mounted) {
              Navigator.of(context).pop();
            }
          }
        },
        child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              Cards cards = Cards(context: context);
              return Consumer<AIEngine>(builder: (context, engine, child) {
                return Scaffold(
                  appBar: AppBar(
                    leading: Padding(
                      padding: EdgeInsetsGeometry.only(left: 5),
                      child: IconButton(
                          tooltip: engine.dict.value("back"),
                          onPressed: () {
                            Navigator.maybePop(context);
                          },
                          icon: Icon(Icons.arrow_back_rounded)
                      ),
                    ),
                    surfaceTintColor: Colors.transparent,
                    title: Text(engine.promptData.getPromptDisplayName(widget.promptId, engine.dict)),
                    actions: [
                      IconButton(
                        onPressed: () async {
                           final confirmed = await showDialog<bool>(
                             context: context,
                             builder: (dialogContext) => AlertDialog(
                               title: Text(
                                 engine.dict.value("delete_prompt_confirm_title"),
                               ),
                               content: Text(
                                 engine.dict.value("delete_prompt_confirm_desc"),
                               ),
                               actions: [
                                 TextButton(
                                   onPressed: () =>
                                       Navigator.of(dialogContext).pop(false),
                                   child: Text(engine.dict.value("cancel")),
                                 ),
                                 FilledButton(
                                   style: FilledButton.styleFrom(
                                     backgroundColor: colorScheme.error,
                                     foregroundColor: colorScheme.onError,
                                   ),
                                   onPressed: () =>
                                       Navigator.of(dialogContext).pop(true),
                                   child: Text(engine.dict.value("delete")),
                                 ),
                               ],
                             ),
                           );
                           if (confirmed != true || !mounted) return;
                           await engine.promptData.deleteUserPrompt(widget.promptId);
                           if (!mounted) return;
                           setState(() {
                             _hasUnsavedChanges = false;
                           });
                           if (context.mounted) {
                             Navigator.pop(context);
                           }
                        },
                        icon: Icon(Icons.delete_rounded),
                        tooltip: engine.dict.value("delete"),
                      ),
                      IconButton(
                        onPressed: () async {
                           final currentName = engine.promptData.getPromptName(widget.promptId);
                           final defaultName = engine.dict.value("new_prompt_name");
                           final contentToSave = contentController.text;
                           // Always save content immediately so nothing is lost
                           await engine.promptData.addUserPrompt(
                             widget.promptId,
                             currentName,
                             contentToSave,
                             "User",
                           );
                           if (mounted) {
                             setState(() {
                               _initialContent = contentToSave;
                               _hasUnsavedChanges = false;
                             });
                           }
                           if (!context.mounted) return;
                           await showAppToast(
                             engine.dict.value("saved"),
                             context: context,
                           );
                           // If name is still the default sentinel, auto-generate one
                           if (currentName == defaultName) {
                             if (mounted) {
                               setState(() { engine.isLoading = true; });
                             } else {
                               engine.isLoading = true;
                             }
                             try {
                               final oldName = engine.promptData.getPromptName(widget.promptId);
                               if (!recentTitles.contains(oldName)) recentTitles.add(oldName);
                               String newTitle = defaultName;
                               final output = await engine.generatePromptTitle(contentToSave);
                               if (output.isNotEmpty) {
                                 newTitle = output.replaceAll('"', '');
                               }
                               await engine.promptData.addUserPrompt(
                                 widget.promptId,
                                 newTitle,
                                 contentToSave,
                                 "User",
                               );
                             } finally {
                               engine.isLoading = false;
                               if (mounted) {
                                 setState(() {});
                               }
                             }
                           }
                        },
                        icon: Icon(Icons.save_rounded),
                        tooltip: engine.dict.value("save"),
                      ),
                    ],
                  ),
                  body: CustomScrollView(
                    slivers: <Widget>[
                      SliverToBoxAdapter(
                        child: M3xAdaptiveContentFrame(
                          maxWidth: 880.0,
                          child: PaiosMotionBlur(
                            child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            cards.cardGroup([
                              if(!engine.isLoading)
                                CardContents.doubleTap(
                                    title: engine.promptData.getPromptDisplayName(widget.promptId, engine.dict),
                                    subtitle: engine.dict.value("change_name"),
                                    action: (){
                                      List<Widget> cardlist = [];
                                      if(recentTitles.isNotEmpty) {
                                        for (int i = 0; i < recentTitles.length; i++) {
                                          cardlist.add(
                                              CardContents.halfTap(
                                                  title: recentTitles[i],
                                                  subtitle: "",
                                                  action: () {
                                                    String oldName = recentTitles[i];
                                                    recentTitles.remove(recentTitles[i]);
                                                    Navigator.of(context).pop();
                                                    setState(() {
                                                      engine.promptData.addUserPrompt(
                                                        widget.promptId, 
                                                        oldName, 
                                                        contentController.text, 
                                                        "User"
                                                      );
                                                    });
                                                  }
                                              )
                                          );
                                        }
                                      }
                                      nameController.text = engine.promptData.getPromptDisplayName(widget.promptId, engine.dict);
                                      showDialog(
                                        context: context,
                                        builder: (BuildContext newContext) => AlertDialog(
                                          contentPadding: EdgeInsets.symmetric(
                                              horizontal: 0,
                                              vertical: 15
                                          ),
                                          titlePadding: EdgeInsets.only(
                                              top: 20,
                                              right: 20,
                                              left: 20
                                          ),
                                          title: Text(engine.dict.value("edit_name")),
                                          content: Container(
                                              constraints:BoxConstraints(
                                                  minHeight: 0,
                                                  maxHeight: 300
                                              ),
                                              child: Column(
                                                mainAxisSize: MainAxisSize.min,
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Padding(
                                                    padding: EdgeInsetsGeometry.symmetric(
                                                        horizontal: 15
                                                    ),
                                                    child: Row(
                                                        crossAxisAlignment: CrossAxisAlignment.center,
                                                        children: [
                                                          Expanded(
                                                              child: TextField(
                                                                controller: nameController,
                                                                autofocus: true,
                                                                keyboardType: TextInputType.text,
                                                                decoration: InputDecoration(
                                                                  labelText: engine.dict.value("prompt_name"),
                                                                  border: OutlineInputBorder(
                                                                      borderRadius: BorderRadius.all(Radius.circular(20)),
                                                                      borderSide: BorderSide(color: Colors.grey)
                                                                  ),
                                                                ),
                                                              )
                                                          ),
                                                          Padding(
                                                            padding: const EdgeInsets.only(left: 15),
                                                            child: IconButton(
                                                                onPressed: () async {
                                                                  if(nameController.text.isEmpty){
                                                                    await showAppToast(
                                                                      engine.dict.value("name_wrong"),
                                                                      context: context,
                                                                    );
                                                                  }else {
                                                                    setState(() {
                                                                      engine.promptData.addUserPrompt(
                                                                         widget.promptId, 
                                                                         nameController.text.trim(), 
                                                                         contentController.text, 
                                                                         "User"
                                                                      );
                                                                    });
                                                                    Navigator.of(newContext).pop();
                                                                  }
                                                                },
                                                                icon: const Icon(Icons.save_rounded)
                                                            )
                                                          ,)
                                                        ]
                                                    ),
                                                  ),
                                                  if(cardlist.isNotEmpty)Category.settings(
                                                      title: engine.dict.value("previous_names"),
                                                      context: context
                                                  ),
                                                  if(cardlist.isNotEmpty)Container(
                                                    constraints: BoxConstraints(
                                                        minHeight: 0,
                                                        maxHeight: 194
                                                    ),
                                                    child: SingleChildScrollView(
                                                        child: cards.cardGroup(cardlist)
                                                    ),
                                                  )
                                                ],
                                              )
                                          ),
                                        ),
                                      );
                                    },
                                    icon: Icons.auto_awesome_rounded,
                                    secondAction: () async {
                                      String newTitle = engine.dict.value("generating_title");
                                      final contentToSave = contentController.text;
                                      setState(() {
                                        engine.isLoading = true;
                                      });
                                      try {
                                        String oldName = engine.promptData.getPromptName(widget.promptId);
                                        if (!recentTitles.contains(oldName)) {
                                          recentTitles.add(oldName);
                                        }
                                        final output = await engine.generatePromptTitle(contentToSave);
                                        if (output.isNotEmpty) {
                                          newTitle = output.replaceAll('"', '');
                                        }
                                        await engine.promptData.addUserPrompt(
                                           widget.promptId,
                                           newTitle,
                                           contentToSave,
                                           "User",
                                        );
                                        if (mounted) {
                                          setState(() {
                                            _initialContent = contentToSave;
                                            _hasUnsavedChanges = false;
                                          });
                                        }
                                      } finally {
                                        engine.isLoading = false;
                                        if (mounted) {
                                          setState(() {});
                                        }
                                      }
                                    }
                                ),
                              if(engine.isLoading)
                                CardContents.progress(
                                    title: engine.dict.value("generating_title"),
                                    subtitle: "",
                                    subsubtitle: "",
                                    progress: 0
                                )
                            ]),
                            Padding(
                                padding: EdgeInsets.all(15),
                                child: TextField(
                                    controller: contentController,
                                    maxLines: null,
                                    minLines: 15,
                                    decoration: InputDecoration(
                                      hintText: engine.dict.value("prompt_content_hint"),
                                      border: OutlineInputBorder(
                                          borderRadius: BorderRadius.all(Radius.circular(20)),
                                      ),
                                    ),
                                    onChanged: (val) {
                                      if (!_isInitialized) return;
                                      final dirty = val != _initialContent;
                                      if (dirty != _hasUnsavedChanges) {
                                        setState(() {
                                          _hasUnsavedChanges = dirty;
                                        });
                                      }
                                    },
                                )
                            ),
                            text.infoShort(
                              title: engine.dict.value("prompt_md_desc"),
                              subtitle: engine.dict.value("prompt_md_docs_link"),
                              action: () async {
                                await launchUrl(
                                    Uri.parse('https://docs.github.com/en/get-started/writing-on-github/getting-started-with-writing-and-formatting-on-github/basic-writing-and-formatting-syntax'),
                                    mode: LaunchMode.externalApplication
                                );
                              },
                              context: context,
                            ),
                          ],
                        ),
                      ),
                    ),
                    ),
                    ],
                  ),
                );
              });
            }
        )
    );
  }
}
