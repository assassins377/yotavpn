import '../config/app_settings.dart';
import '../profiles/profile.dart';

/// The profile, detour chain, settings and config captured for one connection.
typedef ConnectionSnapshot = ({Profile profile, List<Profile> profiles, AppSettings settings, String config});
