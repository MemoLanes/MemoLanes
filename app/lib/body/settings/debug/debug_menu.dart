import 'package:memolanes/common/log.dart';
import 'package:memolanes/common/mmkv_util.dart';

bool get debugMenuVisible => MMKVUtil.getBool(MMKVKey.debugMenuVisible);

bool setDebugMenuVisible(bool visible) {
  if (MMKVUtil.putBool(MMKVKey.debugMenuVisible, visible)) return true;
  log.warning('[Settings] Failed to save debug menu visibility ($visible)');
  return false;
}
