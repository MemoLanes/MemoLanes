import 'package:memolanes/common/app_translation_loader.dart';

typedef RecordingNotificationText = ({
  String channelName,
  String title,
  String text,
});

Future<RecordingNotificationText> loadRecordingNotificationText() async {
  final ui = await AppTranslationLoader.loadUi(preferredAppLocale);
  final strings = ui['location_service'] as Map<String, dynamic>;
  return (
    channelName:
        strings['android_foreground_notification_channel_name'] as String,
    title: strings['android_foreground_notification_title'] as String,
    text: strings['android_foreground_notification_text'] as String,
  );
}
