import 'package:own_member/own_member.dart';
import 'package:own_root/own_root.dart';

/// What a locked package gets of the packages its lock belongs to.
String back() => '${root()}, ${member()}';
