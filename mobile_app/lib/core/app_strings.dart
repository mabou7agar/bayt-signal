import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

import '../models/system_models.dart';

class AppStrings {
  const AppStrings(this.languageCode);

  final String languageCode;
  String get numberLocale => languageCode == 'ar' ? 'ar_EG' : languageCode;
  static const supportedLocales = [Locale('en'), Locale('ar')];
  static const delegate = _AppStringsDelegate();

  static AppStrings of(BuildContext context) =>
      Localizations.of<AppStrings>(context, AppStrings)!;

  static AppStrings forLocale(Locale locale) =>
      AppStrings(locale.languageCode == 'ar' ? 'ar' : 'en');

  String text(String message, [List<Object?> values = const []]) {
    if (message == 'Alarm relay is active on Raspberry Pi') {
      message = 'The controller’s alarm relay is active';
    }
    final template =
        languageCode == 'ar' ? _arabic[message] ?? message : message;
    return template.replaceAllMapped(RegExp(r'\{(\d+)\}'), (match) {
      final index = int.parse(match[1]!);
      if (index >= values.length) return match[0]!;
      final value = values[index];
      return value is num
          ? NumberFormat.decimalPattern(numberLocale).format(value)
          : '${value ?? ''}';
    });
  }

  String category(String category) =>
      languageCode == 'ar' ? text(category) : category.toUpperCase();

  String action(String action) =>
      languageCode == 'ar' ? _actions[action] ?? action : action;

  String deviceLabel(String name) =>
      languageCode == 'ar' ? _deviceLabels[name] ?? name : name;

  static const _deviceLabels = {
    'Front Door Contact': 'مستشعر الباب الأمامي',
    'Hallway Motion (PIR)': 'مستشعر حركة الممر',
    'Gas / Smoke Detector': 'كاشف الغاز والدخان',
    'Auxiliary Input': 'المدخل المساعد',
    'Living Room Light': 'إضاءة غرفة المعيشة',
    'Entrance Light': 'إضاءة المدخل',
    'Auxiliary Relay': 'المرحّل المساعد',
    'Alarm Siren': 'صفّارة الإنذار',
  };

  String alarmPattern(AlarmStatus alarm) {
    if (languageCode != 'ar') return alarm.patternSummary;
    final pattern =
        alarm.mode == 'pulse'
            ? text('Pulse {0}s/{1}s × {2}', [
              alarm.onSeconds,
              alarm.offSeconds,
              alarm.repeatCount == 0 ? '∞' : alarm.repeatCount,
            ])
            : text('Continuous');
    final stop =
        alarm.stopAfterSeconds > 0
            ? text('Auto-stop {0}s', [alarm.stopAfterSeconds])
            : text('Until Snooze/Stop');
    return '$pattern • $stop';
  }

  static const _actions = {
    'triggered': 'انطلاق الإنذار',
    'dismissed': 'إيقاف الإنذار',
    'snoozed': 'غفوة',
    'armed': 'تفعيل المراقبة',
    'disarmed': 'إيقاف المراقبة',
    'on': 'تشغيل',
    'off': 'إيقاف',
    'relay_on': 'تشغيل المرحّل',
    'relay_off': 'إيقاف المرحّل',
    'renamed': 'تغيير الاسم',
    'added': 'إضافة',
    'service_start': 'بدء الخدمة',
    'dvr_config_updated': 'تحديث إعدادات المسجّل',
  };

  static const _arabic = {
    'Bayt Signal': 'إشارة البيت',
    'GPIO Sensors': 'المستشعرات',
    'Activity Log': 'سجل النشاط',
    'Settings': 'الإعدادات',
    'Relays': 'المرحّلات',
    'Sensors': 'المستشعرات',
    'View only': 'عرض فقط',
    'Selected devices': 'أجهزة محددة',
    'Settings access': 'صلاحية الإعدادات',
    'Full access': 'وصول كامل',
    'Paired phones': 'الهواتف المقترنة',
    'Pair another phone': 'إقران هاتف آخر',
    'The new phone scans the code on the home Wi-Fi and starts with View only access.':
        'امسح الرمز من الهاتف الجديد وهو متصل بشبكة المنزل. يبدأ بصلاحية العرض فقط.',
    'Setup QR code': 'رمز QR للإعداد',
    'Generate setup QR': 'إنشاء رمز QR للإعداد',
    'Expires in {0} seconds': 'تنتهي الصلاحية خلال {0} ثانية',
    'Setup link copied.': 'تم نسخ رابط الإعداد.',
    'Copy setup link': 'نسخ رابط الإعداد',
    'Cancel invitation': 'إلغاء الدعوة',
    'This setup code expired.': 'انتهت صلاحية رمز الإعداد.',
    'Add relay': 'إضافة مرحّل',
    'Add this relay?': 'إضافة هذا المرحّل؟',
    'The controller will configure an output on the selected BCM pin. Check the pin and polarity on your installed relay module.':
        'ستُهيّأ نقطة BCM المحددة كمخرج. تحقّق من النقطة وقطبية وحدة المرحّل المركّبة.',
    'Relay input polarity': 'قطبية دخل المرحّل',
    'Active low': 'تنشيط بالمستوى المنخفض',
    'Active high': 'تنشيط بالمستوى المرتفع',
    'GPIO pin (BCM)': 'نقطة GPIO ‏(BCM)',
    'No spare relay GPIO pins are available.':
        'لا توجد نقاط GPIO متاحة لمرحّل إضافي.',
    'This GPIO pin is no longer available. Choose another pin.':
        'لم تعد نقطة GPIO هذه متاحة. اختر نقطة أخرى.',
    'Approve the wired relay pins on the controller first.':
        'حدّد على وحدة التحكّم نقاط GPIO الموصولة بالمرحّلات أولاً.',
    'Relay added.': 'تمت إضافة المرحّل.',
    '{0} • This phone': '{0} • هذا الهاتف',
    'Change this phone’s access?': 'تغيير صلاحيات هذا الهاتف؟',
    'Change access': 'تغيير الصلاحيات',
    'You will lose access to phone management and DVR settings on this phone.':
        'ستفقد صلاحية إدارة الهواتف وإعدادات مسجّل الكاميرات على هذا الهاتف.',
    'This phone will disconnect. Use a new QR code to reconnect it.':
        'سيُقطع اتصال هذا الهاتف. استخدم رمز QR جديداً لإعادة اقترانه.',
    'Check the values you entered.': 'تحقق من القيم التي أدخلتها.',
    'Enter a private IPv4 address.': 'أدخل عنوان IPv4 خاصاً بالشبكة المحلية.',
    'Enter a voice code such as en or ar.': 'أدخل رمز لغة الصوت مثل en أو ar.',
    'Start the spoken phrase with a word.': 'ابدأ العبارة المنطوقة بكلمة.',
    'Phone {0}': 'الهاتف {0}',
    'Pair a phone on the controller display.':
        'أقرن هاتفًا من شاشة وحدة التحكم.',
    'Phone name': 'اسم الهاتف',
    'Access role': 'دور الوصول',
    'Devices this phone can control':
        'الأجهزة التي يستطيع هذا الهاتف التحكم فيها',
    'Sensor • BCM {0}': 'مستشعر • BCM {0}',
    'Save permissions': 'حفظ الصلاحيات',
    'Forget phone': 'إلغاء إقران الهاتف',
    'Forget this phone?': 'هل تريد إلغاء إقران هذا الهاتف؟',
    'It will need a new QR code to connect again.':
        'سيحتاج إلى رمز QR جديد للاتصال مجددًا.',
    'This action requires Full access.':
        'يتطلب هذا الإجراء صلاحية الوصول الكامل.',
    'Controller is offline': 'وحدة التحكم غير متصلة',
    'The controller could not complete the request. Try again.':
        'تعذّر على وحدة التحكم إتمام الطلب. حاول مجددًا.',
    'Re-enter the DVR password when changing its connection.':
        'أعد إدخال كلمة مرور مسجّل الكاميرات عند تغيير بيانات اتصاله.',
    'Refresh': 'تحديث',
    'DVR settings': 'إعدادات مسجّل الكاميرات',
    'Connection and audio': 'الاتصال والصوت',
    'Cameras': 'الكاميرات',
    'Motion relay routing is enabled.':
        'التحكم في المرحّلات عند رصد الحركة مفعّل.',
    'Motion relay routing is off.': 'التحكم في المرحّلات عند رصد الحركة متوقف.',
    'Motion relay {0}': 'مرحّل الحركة {0}',
    'Voice alerts {0}': 'التنبيهات الصوتية {0}',
    'On': 'مفعّلة',
    'Off': 'متوقفة',
    'DVR settings applied.': 'تم تطبيق إعدادات مسجّل الكاميرات.',
    'DVR settings saved. Restart the DVR listener from the Pi to apply them.':
        'حُفظت الإعدادات. أعد تشغيل خدمة مسجّل الكاميرات من الجهاز لتطبيقها.',
    'DVR local IP': 'عنوان IP المحلي للمسجّل',
    'HTTP port': 'منفذ HTTP',
    'DVR username': 'اسم مستخدم المسجّل',
    'DVR password': 'كلمة مرور المسجّل',
    'A password is saved. Re-enter it if the connection changes.':
        'توجد كلمة مرور محفوظة. أعد إدخالها عند تغيير بيانات الاتصال.',
    'Cooldown (seconds)': 'الفاصل بين التنبيهات (بالثواني)',
    'Voice volume (%)': 'مستوى الصوت (%)',
    'Voice language code': 'رمز لغة الصوت',
    'Speech speed (words per minute)': 'سرعة النطق (كلمة في الدقيقة)',
    'Enable motion relay routing': 'تفعيل التحكم في المرحّلات عند الحركة',
    'Required': 'حقل مطلوب',
    'Saving…': 'جارٍ الحفظ…',
    'Save DVR settings': 'حفظ إعدادات المسجّل',
    'Enter a value from {0} to {1}.': 'أدخل قيمة من {0} إلى {1}.',
    'Camera {0}': 'الكاميرا {0}',
    'Camera name': 'اسم الكاميرا',
    'Voice alerts': 'التنبيهات الصوتية',
    'Spoken fallback phrase': 'العبارة الصوتية البديلة',
    'Trigger relay on motion': 'تشغيل المرحّل عند رصد الحركة',
    'Target relay': 'المرحّل المستهدف',
    'Relay {0}': 'المرحّل {0}',
    'Relay pattern': 'نمط تشغيل المرحّل',
    'Pulse': 'متقطّع',
    'Start delay (seconds)': 'تأخير البدء (بالثواني)',
    'Auto-stop (seconds, 0 is manual)':
        'الإيقاف التلقائي (بالثواني، ٠ للإيقاف اليدوي)',
    'Pulse on (seconds)': 'مدة التشغيل (بالثواني)',
    'Pulse off (seconds)': 'مدة التوقف (بالثواني)',
    'Repeats (0 is until stopped)': 'عدد التكرارات (٠ حتى الإيقاف)',
    'Save camera settings': 'حفظ إعدادات الكاميرا',
    'Tests use the saved camera settings.':
        'تستخدم الاختبارات إعدادات الكاميرا المحفوظة.',
    'Test voice': 'اختبار الصوت',
    'Test alarm': 'اختبار الإنذار',
    'Voice test completed.': 'اكتمل اختبار الصوت.',
    'Voice playback failed.': 'تعذّر تشغيل الصوت.',
    'Test the saved alarm rule?': 'هل تريد اختبار قاعدة الإنذار المحفوظة؟',
    'This activates the saved relay and may sound the alarm.':
        'سيؤدي ذلك إلى تشغيل المرحّل المحفوظ وقد يطلق الإنذار.',
    'Alarm test started.': 'بدأ اختبار الإنذار.',
    'View sensor status and recent triggers.':
        'عرض حالة المستشعرات والتنبيهات الأخيرة.',
    'GPIO board': 'لوحة GPIO',
    'Pinch to zoom and drag to move around the diagram.':
        'باعد بين إصبعين للتكبير، واسحب للتنقّل في المخطط.',
    'Board diagram with physical pin numbers and GPIO labels':
        'مخطط اللوحة بأرقام الأطراف الفعلية وتسميات GPIO',
    'The diagram could not be loaded.': 'تعذّر تحميل المخطط.',
    'Zoom in': 'تكبير',
    'Zoom out': 'تصغير',
    'Fit diagram': 'ملاءمة المخطط',
    'Activity': 'النشاط',
    'Language': 'اللغة',
    'System language': 'لغة الجهاز',
    'Could not save language.': 'تعذّر حفظ اللغة.',
    'Rename Relay {0}': 'إعادة تسمية المرحّل {0}',
    'Relay Name': 'اسم المرحّل',
    'Cancel': 'إلغاء',
    'Save': 'حفظ',
    'Live (Simulation)': 'محاكاة مباشرة',
    'Controller online': 'متصل',
    'Connecting...': 'جارٍ الاتصال…',
    'Setup Needed': 'يلزم الإعداد',
    'Offline': 'غير متصل',
    'Connect to your controller': 'الاتصال بوحدة التحكم',
    'Choose Pair phone on the controller display, then scan the setup QR.':
        'اختر إقران الهاتف على شاشة وحدة التحكم، ثم امسح رمز الإعداد.',
    'Open Connection Settings': 'فتح إعدادات الاتصال',
    'Scan setup QR': 'مسح رمز الإعداد',
    'Choose Pair phone on the controller display and scan the QR on its home network.':
        'اختر إقران الهاتف على شاشة وحدة التحكم، ثم امسح الرمز وأنت متصل بشبكة المنزل.',
    'With remote access enabled, the app uses Cloudflare away from home.':
        'عند تفعيل الوصول عن بُعد، يستخدم التطبيق Cloudflare خارج المنزل.',
    'Pairing saved. Check your internet or join the home network.':
        'تم حفظ الإقران. تحقّق من اتصالك بالإنترنت أو اتصل بشبكة المنزل.',
    'Controller unreachable. Check your internet or join its home network.':
        'يتعذّر الوصول إلى وحدة التحكم. تحقّق من اتصالك بالإنترنت أو اتصل بشبكة المنزل.',
    'Cloudflare could not authenticate this connection. Scan a new setup QR on the home network.':
        'تعذّر توثيق الاتصال عبر Cloudflare. امسح رمز إعداد جديدًا على شبكة المنزل.',
    'Connect to this controller?': 'هل تريد الاتصال بوحدة التحكم هذه؟',
    'Connect': 'اتصال',
    'Scan another QR': 'مسح رمز آخر',
    'Setup link': 'رابط الإعداد',
    'Continue': 'متابعة',
    'Use camera': 'استخدام الكاميرا',
    'Camera unavailable. You can paste a setup link.':
        'الكاميرا غير متاحة. يمكنك لصق رابط الإعداد.',
    'Paste setup link': 'لصق رابط الإعداد',
    'This is not a controller setup QR.':
        'هذا الرمز ليس رمز إعداد لوحدة التحكم.',
    'This QR has expired or was already used. Generate a new one.':
        'انتهت صلاحية الرمز أو استُخدم من قبل. أنشئ رمزًا جديدًا.',
    'Could not pair. Check local network access and generate a new QR.':
        'تعذّر الإقران. تحقّق من الوصول إلى الشبكة المحلية وأنشئ رمزًا جديدًا.',
    'This connection needs a new setup QR.':
        'يحتاج هذا الاتصال إلى رمز إعداد جديد.',
    'Controller unreachable. Join its network or use Manual connection for remote access.':
        'تعذّر الوصول إلى وحدة التحكم. اتصل بشبكتها أو اختر الاتصال اليدوي للوصول عن بُعد.',
    'Pairing saved. Reconnect on the same network.':
        'تم حفظ الإقران. أعد الاتصال على الشبكة نفسها.',
    'Controller started': 'بدأ تشغيل وحدة التحكم',
    'Saving manual settings switches away from the paired connection.':
        'سيؤدي حفظ الإعدادات اليدوية إلى التبديل من الاتصال المقترن.',
    '4-Channel Relay Module': 'التحكم في المرحّلات',
    'Long-press to rename': 'اضغط مطولًا لتغيير الاسم',
    'AUX alarm speaker': 'سماعة الإنذار AUX',
    'PLAYING': 'قيد التشغيل',
    'Plays {0} on AUX out when alarm triggers':
        'يُشغّل الملف {0} عبر منفذ AUX عند إطلاق الإنذار',
    'Test AUX': 'اختبار الصوت',
    'Relay {0} • BCM {1}': 'المرحّل {0} • BCM {1}',
    'ALARM': 'إنذار',
    'Arm a connected sensor to let it trigger the alarm.':
        'فعّل مراقبة المستشعر المتصل ليتمكّن من إطلاق الإنذار.',
    'Connect to the controller to load sensors':
        'اتصل بوحدة التحكم لعرض المستشعرات',
    'Add sensor': 'إضافة مستشعر',
    'Retry': 'إعادة المحاولة',
    'Adding sensor…': 'جارٍ إضافة المستشعر…',
    'Remove sensor': 'إزالة المستشعر',
    'Manage {0}': 'إدارة {0}',
    'Remove {0}?': 'هل تريد إزالة {0}؟',
    'The controller will stop monitoring this input. Its past activity stays in the log.':
        'سيتوقف الخادم عن مراقبة هذا المدخل. وسيبقى نشاطه السابق في السجل.',
    'No sensors configured.': 'لا توجد مستشعرات مضافة.',
    'Sensor name': 'اسم المستشعر',
    'Enter a sensor name.': 'أدخل اسم المستشعر.',
    'GPIO input': 'مدخل GPIO',
    'Choose a GPIO input.': 'اختر مدخل GPIO.',
    'BCM {0}': 'BCM {0}',
    'Sensor type': 'نوع المستشعر',
    'Generic': 'عام',
    'Door contact': 'مستشعر باب',
    'Motion': 'حركة',
    'Gas or smoke': 'غاز أو دخان',
    'Water': 'مياه',
    'Trigger level': 'مستوى إشارة التنبيه',
    'Low': 'منخفض',
    'High': 'مرتفع',
    'Use internal pull-up': 'استخدام مقاومة سحب داخلية إلى الأعلى',
    'Switch off to use the internal pull-down.':
        'أوقف هذا الخيار لاستخدام مقاومة السحب الداخلية إلى الأسفل.',
    'New sensors start disarmed.':
        'تبدأ المستشعرات الجديدة دون تفعيل المراقبة.',
    'Sensor management is unavailable on the controller.':
        'ميزة إدارة المستشعرات غير متاحة على الخادم.',
    'That GPIO pin is no longer available.': 'مدخل GPIO هذا لم يعد متاحًا.',
    'The controller could not configure the GPIO input.':
        'تعذّر ضبط مدخل GPIO على الخادم.',
    'Use at most 48 characters.': 'استخدم ٤٨ حرفًا على الأكثر.',
    'Check the sensor name and input settings.':
        'تحقّق من اسم المستشعر وإعدادات المدخل.',
    'The controller took too long to respond. Check the sensor list before retrying.':
        'تأخّر الخادم في الرد. تحقّق من قائمة المستشعرات قبل إعادة المحاولة.',
    'Could not load available GPIO pins.': 'تعذّر تحميل مداخل GPIO المتاحة.',
    'No GPIO inputs are available.': 'لا توجد مداخل GPIO متاحة.',
    'GPIO sensors are disabled on the controller.':
        'مستشعرات GPIO معطّلة على الخادم.',
    'Could not add sensor.': 'تعذّرت إضافة المستشعر.',
    'Could not remove sensor.': 'تعذّرت إزالة المستشعر.',
    'Added sensor {0}': 'تمت إضافة المستشعر {0}',
    'Removed sensor {0}': 'تمت إزالة المستشعر {0}',
    'Never triggered': 'لم يُطلق من قبل',
    'TRIGGERED': 'نشط',
    'Normal': 'طبيعي',
    'Armed': 'مراقَب',
    'Disarmed': 'غير مراقَب',
    'Reset Mock Sensor': 'إعادة ضبط المستشعر التجريبي',
    'Simulate Sensor Trigger': 'محاكاة تنبيه المستشعر',
    'No activity events yet': 'لا توجد أحداث بعد',
    'Original activity details': 'التفاصيل الأصلية للنشاط',
    'Shows the original controller message': 'يعرض الرسالة الأصلية من الخادم',
    'Turned on {0}': 'تم تشغيل {0}',
    'Turned off {0}': 'تم إيقاف {0}',
    'Activity detected by {0}': 'رصد {0} نشاطًا',
    'Updated settings for {0}': 'تم تحديث إعدادات {0}',
    'Alarm triggered on relay {0}': 'انطلق الإنذار على المرحّل {0}',
    'Alarm stopped on relay {0}': 'تم إيقاف الإنذار على المرحّل {0}',
    'alarm': 'إنذار',
    'relay': 'مرحّل',
    'sensor': 'مستشعر',
    'system': 'النظام',
    'Connected to the controller.': 'تم الاتصال بوحدة التحكم.',
    'Connection failed: {0}': 'تعذّر الاتصال: {0}',
    'Settings saved & reconnecting...': 'تم حفظ الإعدادات. جارٍ إعادة الاتصال…',
    'Manual connection': 'الاتصال اليدوي',
    'Use your existing network or remote access credentials.':
        'استخدم بيانات الاتصال الحالية بالشبكة أو الوصول عن بُعد.',
    'Controller address': 'عنوان وحدة التحكم',
    'App API Key (X-API-Key)': 'مفتاح API للتطبيق (X-API-Key)',
    'CF-Access-Client-Id (Optional for LAN)':
        'معرّف عميل Cloudflare (اختياري محليًا)',
    'CF-Access-Client-Secret (Optional for LAN)':
        'سر عميل Cloudflare (اختياري محليًا)',
    'Alarm & Device Preferences': 'تفضيلات الإنذار والجهاز',
    'Device Name (shown in activity logs)': 'اسم الجهاز (يظهر في سجل النشاط)',
    'Default Snooze Duration': 'مدة الغفوة الافتراضية',
    '{0} min': '{0} د',
    'Controller software version {0}': 'إصدار برنامج وحدة التحكم {0}',
    'Firebase Push (FCM) Active': 'إشعارات Firebase مفعّلة',
    'Firebase Push Not Configured': 'إشعارات Firebase غير مهيّأة',
    'Background & lock-screen alarms enabled':
        'الإنذارات متاحة في الخلفية وعلى شاشة القفل',
    'Add google-services.json / GoogleService-Info.plist to enable background push':
        'أضف ملفات إعداد Firebase لتفعيل إشعارات الخلفية',
    'Test': 'اختبار',
    'Save & Connect': 'حفظ واتصال',
    'ALARM ACTIVE — RELAY {0}': 'الإنذار نشط — المرحّل {0}',
    'Relay energized': 'المرحّل يعمل',
    'Full Screen Alarm': 'عرض الإنذار بملء الشاشة',
    'Snooze {0}m': 'غفوة {0} د',
    'Close Alarm': 'إيقاف الإنذار',
    'ALARM SNOOZED  •  {0}': 'الإنذار في وضع الغفوة • {0}',
    'Relay {0} paused. Will re-trigger automatically unless closed.':
        'المرحّل {0} متوقف مؤقتًا. سيعود الإنذار تلقائيًا ما لم توقفه.',
    '+{0}m Snooze': 'غفوة {0} د',
    'Alarm Ready (Idle)': 'الإنذار جاهز',
    'Linked to Relay 4 • Tap Test to trigger':
        'مرتبط بالمرحّل 4 • اضغط لإطلاق الإنذار',
    'Trigger': 'إطلاق الإنذار',
    'RELAY {0} ENERGIZED': 'المرحّل {0} يعمل',
    'HOME ALARM TRIGGERED': 'إنذار المنزل نشط',
    'Alarm relay is currently ON': 'مرحّل الإنذار يعمل الآن',
    'Source: {0}': 'المصدر: {0}',
    'SNOOZE ALARM (TURNS RELAY OFF TEMPORARILY)':
        'غفوة الإنذار توقف المرحّل مؤقتًا',
    '{0}m': '{0} د',
    'CLOSE / DISMISS ALARM': 'إيقاف الإنذار',
    'Continuous': 'مستمر',
    'Auto-stop {0}s': 'إيقاف تلقائي بعد {0} ث',
    'Until Snooze/Stop': 'حتى الغفوة أو الإيقاف',
    'Pulse {0}s/{1}s × {2}': 'نبضات {0} ث / {1} ث × {2}',
    'Home Alarm Alerts': 'تنبيهات إنذار المنزل',
    'Urgent alerts from your home controller':
        'تنبيهات الإنذار العاجلة من وحدة التحكم',
    'Alarm closed': 'تم إيقاف الإنذار',
    'Snooze': 'غفوة',
    'Alarm Snoozed': 'الإنذار في وضع الغفوة',
    'HOME ALARM ACTIVE': 'إنذار المنزل نشط',
    'ALARM TRIGGERED': 'تم إطلاق الإنذار',
    'The controller’s alarm relay is active':
        'مرحّل الإنذار في وحدة التحكم نشط',
    'Alarm snoozed': 'الإنذار في وضع الغفوة',
    'Relay {0} is active': 'المرحّل {0} نشط',
    'Snoozed for {0} min (Relay OFF)': 'غفوة لمدة {0} د. المرحّل متوقف.',
  };
}

class _AppStringsDelegate extends LocalizationsDelegate<AppStrings> {
  const _AppStringsDelegate();

  @override
  bool isSupported(Locale locale) => AppStrings.supportedLocales.any(
    (item) => item.languageCode == locale.languageCode,
  );

  @override
  Future<AppStrings> load(Locale locale) =>
      SynchronousFuture(AppStrings.forLocale(locale));

  @override
  bool shouldReload(_AppStringsDelegate old) => false;
}

extension AppCopy on BuildContext {
  AppStrings get appStrings => AppStrings.of(this);

  String tr(String message, [List<Object?> values = const []]) =>
      appStrings.text(message, values);
}
