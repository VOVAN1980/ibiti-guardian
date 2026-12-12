import 'package:ibiti_guardian/models/notification_settings.dart';
import 'package:ibiti_guardian/models/sound_settings.dart';
import 'package:ibiti_guardian/models/ai_personality.dart';

class AppSettings {
  final String languageCode;
  final bool hasSelectedLanguage;
  final bool hasRequestedPush;
  final NotificationSettings notificationSettings;
  final SoundSettings soundSettings;
  final bool quietModeEnabled;
  final String quietModeStart; // HH:mm
  final String quietModeEnd; // HH:mm
  final bool isNeuralOperatorEnabled;
  final String? geminiApiKey; // kept for backward-compat / migration
  final String? openaiApiKey;
  final String selectedMascotPath;
  final String? preferredAiVoiceId;
  final AiPersonality aiPersonality;

  AppSettings({
    this.languageCode = '',
    this.hasSelectedLanguage = false,
    this.hasRequestedPush = false,
    NotificationSettings? notificationSettings,
    SoundSettings? soundSettings,
    this.quietModeEnabled = false,
    this.quietModeStart = "22:00",
    this.quietModeEnd = "08:00",
    this.isNeuralOperatorEnabled = true, // Default to true if key exists
    this.geminiApiKey,
    this.openaiApiKey,
    this.selectedMascotPath = 'assets/mascot/neural/female_premium.png',
    this.preferredAiVoiceId,
    this.aiPersonality = AiPersonality.smart,
  })  : notificationSettings = notificationSettings ?? NotificationSettings(),
        soundSettings = soundSettings ?? SoundSettings();

  AppSettings copyWith({
    String? languageCode,
    bool? hasSelectedLanguage,
    bool? hasRequestedPush,
    NotificationSettings? notificationSettings,
    SoundSettings? soundSettings,
    bool? quietModeEnabled,
    String? quietModeStart,
    String? quietModeEnd,
    bool? isNeuralOperatorEnabled,
    String? geminiApiKey,
    String? openaiApiKey,
    String? selectedMascotPath,
    String? preferredAiVoiceId,
    AiPersonality? aiPersonality,
  }) {
    return AppSettings(
      languageCode: languageCode ?? this.languageCode,
      hasSelectedLanguage: hasSelectedLanguage ?? this.hasSelectedLanguage,
      hasRequestedPush: hasRequestedPush ?? this.hasRequestedPush,
      notificationSettings: notificationSettings ?? this.notificationSettings,
      soundSettings: soundSettings ?? this.soundSettings,
      quietModeEnabled: quietModeEnabled ?? this.quietModeEnabled,
      quietModeStart: quietModeStart ?? this.quietModeStart,
      quietModeEnd: quietModeEnd ?? this.quietModeEnd,
      isNeuralOperatorEnabled:
          isNeuralOperatorEnabled ?? this.isNeuralOperatorEnabled,
      geminiApiKey: geminiApiKey ?? this.geminiApiKey,
      openaiApiKey: openaiApiKey ?? this.openaiApiKey,
      selectedMascotPath: selectedMascotPath ?? this.selectedMascotPath,
      preferredAiVoiceId: preferredAiVoiceId ?? this.preferredAiVoiceId,
      aiPersonality: aiPersonality ?? this.aiPersonality,
    );
  }

  Map<String, dynamic> toJson() => {
        'languageCode': languageCode,
        'hasSelectedLanguage': hasSelectedLanguage,
        'hasRequestedPush': hasRequestedPush,
        'notificationSettings': notificationSettings.toJson(),
        'soundSettings': soundSettings.toJson(),
        'quietModeEnabled': quietModeEnabled,
        'quietModeStart': quietModeStart,
        'quietModeEnd': quietModeEnd,
        'isNeuralOperatorEnabled': isNeuralOperatorEnabled,
        'geminiApiKey': geminiApiKey,
        'openaiApiKey': openaiApiKey,
        'selectedMascotPath': selectedMascotPath,
        'preferredAiVoiceId': preferredAiVoiceId,
        'aiPersonality': aiPersonality.name,
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
        languageCode: json['languageCode'] ?? '',
        hasSelectedLanguage: json['hasSelectedLanguage'] ?? false,
        hasRequestedPush: json['hasRequestedPush'] ?? false,
        notificationSettings: json['notificationSettings'] != null
          ? NotificationSettings.fromJson(json['notificationSettings'])
          : null,
        soundSettings: json['soundSettings'] != null
          ? SoundSettings.fromJson(json['soundSettings'])
          : null,
        quietModeEnabled: json['quietModeEnabled'] ?? false,
        quietModeStart: json['quietModeStart'] ?? "22:00",
        quietModeEnd: json['quietModeEnd'] ?? "08:00",
        isNeuralOperatorEnabled: json['isNeuralOperatorEnabled'] ?? true,
        geminiApiKey: json['geminiApiKey'],
        openaiApiKey: json['openaiApiKey'],
        selectedMascotPath: json['selectedMascotPath'] ??
            'assets/mascot/neural/female_premium.png',
        preferredAiVoiceId: json['preferredAiVoiceId'],
        // 'useStableVoice' (the tts-1 switch, removed 2026-12) is ignored.
        // Older builds saved it under another key, with 'jarvis' for Smart.
        aiPersonality: _parsePersonality(
            json['aiPersonality'] ?? json['jarvisPersonality']),
      );

  static AiPersonality _parsePersonality(dynamic value) {
    if (value is String) {
      return AiPersonality.values.firstWhere(
        (p) => p.name == value,
        orElse: () => AiPersonality.smart,
      );
    }
    return AiPersonality.smart;
  }
}
