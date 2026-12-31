// English receive categories matching Go's pkg/engine/category.go (#459, STO-10).
import 'package:flutter_test/flutter_test.dart';
import 'package:medxfer/platform/storage.dart';

void main() {
  test('each file by its extension, whatever its case', () {
    expect(typeFolderOf('Vacances/IMG_0001.JPG'), 'Images');
    expect(typeFolderOf(r'C:\clips\film.mkv'), 'Videos');
    expect(typeFolderOf('album/01 - titre.flac'), 'Audio');
    expect(typeFolderOf('jeu.apk'), 'Apps');
    expect(typeFolderOf('rapport.pdf'), 'Documents');
    expect(typeFolderOf('archive.zip'), 'Other');
    expect(typeFolderOf('LISEZMOI'), 'Other');
  });

  test('offer subfolder: Folders for folders, shared category for uniform files, empty for mixed', () {
    expect(typeFolderFor(['Vacances/a.jpg', 'Vacances/b.heic']), 'Folders');
    expect(typeFolderFor(['a.jpg', 'b.heic']), 'Images');
    expect(typeFolderFor(['a.jpg', 'clip.mp4']), '');
    expect(typeFolderFor(['jeu.apk']), 'Apps');
    expect(typeFolderFor([]), '');
  });
}
