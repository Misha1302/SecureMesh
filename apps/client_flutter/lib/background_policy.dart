/// Background message delivery stays on only while notifications are on,
/// the profile is not required to lock when hidden, and the system has not
/// stopped the background service.
bool backgroundNotificationsPolicy({
  required bool platformSupports,
  required bool unlocked,
  required bool notifications,
  required bool lockWhenHidden,
  bool stopped = false,
}) => platformSupports && unlocked && notifications && !lockWhenHidden && !stopped;
