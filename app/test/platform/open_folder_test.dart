// "Open the folder" on a computer: the system's file manager, given the folder as one argument.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:medxfer/platform/open_folder.dart';

void main() {
  test('#381 M-24: no file manager to start (xdg-open missing): opening a folder fails quietly', () async {
    final asked = <List<String>>[];
    Future<Process> missing(String exe, List<String> args, {ProcessStartMode mode = ProcessStartMode.normal}) async {
      asked.add([exe, ...args]);
      throw ProcessException(exe, args, 'No such file or directory', 2);
    }

    await SystemFolderOpener(start: missing).open('/home/amadou/Téléchargements');
    expect(asked.single.last, '/home/amadou/Téléchargements', reason: 'the folder as one argument');
  });
}
