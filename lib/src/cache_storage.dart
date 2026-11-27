abstract interface class CacheStorage {
  Future<String?> read(String name);
  Future<void> write(String name, String text);
  Future<Uri?> locate(String name);
  Future<void> remove(String name);
  Future<int> download(String name, Stream<List<int>> bytes, int? expected);
  Future<int?> freeBytes();
  Future<void> cleanOrphans(Set<String> names);
}
