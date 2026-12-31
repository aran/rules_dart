// A locked package that depends on the packages its lock belongs to gets the
// local ones.
import 'package:back/back.dart';

void main() {
  final got = back();
  if (got != 'local root, local member') {
    throw StateError('back(): got "$got"');
  }
}
