import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:android_printer/services/pending_ack_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('parallel acknowledgements do not overwrite each other', () async {
    SharedPreferences.setMockInitialValues({});
    final store = PendingAckStore();
    await Future.wait(List.generate(20, (i) => store.add(PendingPrintAck(
      jobId: 'job-$i', salesOrder: 'SO-$i', printerName: 'Kitchen',
      items: const [],
    ))));
    expect((await store.jobIds()).length, 20);
    await Future.wait([store.remove('job-0'), store.remove('job-1')]);
    expect((await store.jobIds()).length, 18);
  });
}
