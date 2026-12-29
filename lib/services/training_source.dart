import 'dart:typed_data';

import '../models/training_item.dart';

abstract class ITrainingSource {
  String get displayName;
  String? get userName;
  bool get supportsWorkouts;

  Future<List<TrainingItem>> listActivities(String? nameFilter, int limit);
  Future<List<TrainingItem>> listWorkouts(String? nameFilter, int limit);
  Future<Uint8List> downloadActivity(String activityId);
  Future<Map<String, dynamic>> getWorkout(String workoutId);
}

abstract class ITrainingSink {
  Future<String> uploadActivity(String fileName, Uint8List fitBytes);
  Future<String> uploadWorkout(Map<String, dynamic> workout);
}
