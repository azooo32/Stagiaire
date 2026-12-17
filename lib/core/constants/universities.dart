/// Single source of truth for the university list (sign-up, profile, clinical, subscriptions).
/// Names are stored as free text in the DB, so keep the spelling exactly as is.
const List<String> kUniversities = [
  'كلية طب الموصل',
  'كلية طب نينوى',
  'كلية طب بغداد',
  'كلية طب الكندي',
  'كلية طب المستنصرية',
  'كلية طب النهرين',
  'كلية طب البصرة',
  'كلية طب الكوفة',
  'كلية طب كربلاء',
  'كلية طب بابل',
  'كلية طب ديالى',
  'كلية طب كركوك',
  'كلية طب الأنبار',
  'كلية طب القادسية',
  'كلية طب ميسان',
  'كلية طب واسط',
  'كلية طب جابر بن حيان',
  'كلية طب صلاح الدين',
  'كلية طب المثنى',
  'كلية طب ذي قار',
  'كلية طب العميد',
  'كلية طب حمورابي',
  'كلية طب ابن سينا',
  'كلية طب تكريت',
  'كلية طب الجامعة العراقية',
  'كلية طب السليمانية',
  'كلية طب هولير (أربيل)',
  'كلية طب دهوك',
];

/// Study stages offered at sign-up (email and Google). Stored as free text in
/// the DB and used to filter content, so keep the spelling exactly as is.
const List<String> kStages = [
  'المرحلة الأولى',
  'المرحلة الثانية',
  'المرحلة الثالثة',
  'المرحلة الرابعة',
  'المرحلة الخامسة',
  'المرحلة السادسة',
  'طالب امتياز',
  'طبيب مقيم',
  'طبيب أخصائي',
  'طبيب استشاري',
];

/// Specialties of theory courses (courses.specialty). Only medicine today;
/// add a name here when the platform opens another college type.
const List<String> kSpecialties = [
  'طب',
];
