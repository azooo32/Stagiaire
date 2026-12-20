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

/// True when [target] (the university text of a question or a subject: one
/// name, or several separated by , ; / ،) is for [university]. Empty on
/// either side = for everyone. The bank's rule; the SQL functions
/// course_bank_titles / course_bank_questions follow it too.
bool universityMatches(String? target, String? university) {
  if (target == null || target.trim().isEmpty) return true;
  if (university == null || university.trim().isEmpty) return true;

  final t = target.trim().toLowerCase();
  final u = university.trim().toLowerCase();
  if (t.contains(u) || u.contains(t)) return true;
  return t
      .split(RegExp(r'[,;/،]'))
      .map((p) => p.trim())
      .any((p) => p.isNotEmpty && (p.contains(u) || u.contains(p)));
}

/// [universityMatches] for at least one of [universities] (none = no filter).
bool fitsUniversities(String? target, List<String> universities) =>
    universities.isEmpty ||
    universities.any((u) => universityMatches(target, u));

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
