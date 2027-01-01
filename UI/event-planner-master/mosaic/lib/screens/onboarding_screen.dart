import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_theme.dart';
import '../services/local_store.dart';
import '../widgets/gemini_key_field.dart';

/// Saves a `user_profiles` row. Injectable so tests can capture the payload.
typedef ProfileSaver = Future<void> Function(Map<String, dynamic> profile);

/// Builds the `user_profiles` row written at the end of onboarding.
///
/// Fields: user_id, city,
/// preferred_cuisines text[], liked_event_types text[], budget_max int,
/// max_distance_km float.
Map<String, dynamic> buildProfilePayload({
  required String userId,
  required String city,
  required Iterable<String> cuisines,
  required Iterable<String> eventTypes,
  required double budget,
  required double maxDistanceKm,
}) {
  return {
    'user_id': userId,
    'city': city.trim(),
    'preferred_cuisines': cuisines.toList(),
    'liked_event_types': eventTypes.toList(),
    'budget_max': budget.round(),
    'max_distance_km': maxDistanceKm.roundToDouble(),
  };
}

/// Default [ProfileSaver]: keeps the profile on this phone.
Future<void> saveProfileLocally(Map<String, dynamic> profile) =>
    LocalStore.instance.saveProfile(profile);

/// Onboarding screen — collects the user's tastes (and optionally their
/// Gemini API key) and keeps them on this phone.
class OnboardingScreen extends StatefulWidget {
  final VoidCallback onComplete;

  /// Injectable for tests; defaults to [saveProfileLocally].
  final ProfileSaver? saveProfile;

  /// Injectable for tests; defaults to the on-device user.
  final String? Function()? userId;

  /// Injectable for tests; defaults to [LocalStore.setGeminiApiKey].
  final Future<void> Function(String key)? saveApiKey;

  const OnboardingScreen({
    super.key,
    required this.onComplete,
    this.saveProfile,
    this.userId,
    this.saveApiKey,
  });

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  static const maxCityLength = 60;

  final _cityController = TextEditingController(text: 'Chennai');
  final _keyController = TextEditingController();
  double _budget = 2000;
  double _maxDistance = 15;
  final Set<String> _cuisines = {};
  final Set<String> _eventTypes = {};
  bool _saving = false;
  String? _cityError;

  static const _cuisineOptions = [
    'Biryani', 'South Indian', 'Chinese', 'Italian',
    'Street Food', 'Seafood', 'Desserts', 'Japanese',
  ];
  static const _eventOptions = [
    'Concerts', 'Festivals', 'Theatre', 'Sports',
    'Exhibitions', 'Stand-up', 'Workshops', 'Nightlife',
  ];

  @override
  void dispose() {
    _cityController.dispose();
    _keyController.dispose();
    super.dispose();
  }

  String? _currentUserId() {
    if (widget.userId != null) return widget.userId!();
    return localUserId;
  }

  String? _validateCity(String value) {
    final city = value.trim();
    if (city.isEmpty) return 'Enter the city you want plans for.';
    if (city.length < 2) return 'That city name looks too short.';
    if (!RegExp(r"^[\p{L}\p{M} .'-]+$", unicode: true).hasMatch(city)) {
      return 'Use letters only for the city name.';
    }
    return null;
  }

  Future<void> _save() async {
    final cityError = _validateCity(_cityController.text);
    setState(() => _cityError = cityError);
    if (cityError != null) return;

    final uid = _currentUserId();
    if (uid == null) {
      _showError("Couldn't save your preferences. Please try again.");
      return;
    }

    setState(() => _saving = true);
    try {
      final payload = buildProfilePayload(
        userId: uid,
        city: _cityController.text,
        cuisines: _cuisines,
        eventTypes: _eventTypes,
        budget: _budget,
        maxDistanceKm: _maxDistance,
      );
      final key = _keyController.text.trim();
      if (key.isNotEmpty) {
        await (widget.saveApiKey ?? LocalStore.instance.setGeminiApiKey)(key);
      }
      // Saving the profile opens the app, so it goes last.
      await (widget.saveProfile ?? saveProfileLocally)(payload);
      if (mounted) widget.onComplete();
    } catch (e) {
      debugPrint('Onboarding save failed: $e');
      _showError("Couldn't save your preferences. Please try again.");
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AppColors.statusCancelled),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 20),
            Text('Welcome to Carta',
                style: GoogleFonts.outfit(
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textPrimary)),
            const SizedBox(height: 4),
            Text('Your city, mapped for you.',
                style: GoogleFonts.outfit(
                    fontSize: 14, color: AppColors.neonBlue)),
            const SizedBox(height: 8),
            Text(
                'Tell Carta what you like so plans fit you. '
                'You can pick as many cuisines and event types as you want.',
                style: GoogleFonts.outfit(
                    fontSize: 13, color: AppColors.textSecondary, height: 1.5)),
            const SizedBox(height: 28),

            // City input
            _label('Your City'),
            const SizedBox(height: 8),
            _textField(),
            const SizedBox(height: 28),

            // Cuisine chips
            _label('Favourite Cuisines'),
            const SizedBox(height: 10),
            _chipGrid(_cuisineOptions, _cuisines),
            const SizedBox(height: 28),

            // Event type chips
            _label('Event Types You Like'),
            const SizedBox(height: 10),
            _chipGrid(_eventOptions, _eventTypes),
            const SizedBox(height: 28),

            // Budget slider
            _label('Budget — ₹${_budget.round()}'),
            SliderTheme(
              data: SliderThemeData(
                activeTrackColor: AppColors.neonBlue,
                inactiveTrackColor: AppColors.surfaceBorder,
                thumbColor: Colors.white,
                overlayColor: AppColors.neonBlue.withValues(alpha: 0.15),
                thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 8, elevation: 4),
              ),
              child: Slider(
                value: _budget,
                label: '₹${_budget.round()}',
                semanticFormatterCallback: (v) => 'Budget ${v.round()} rupees',
                min: 500,
                max: 5000,
                divisions: 18,
                onChanged: (v) => setState(() => _budget = v),
              ),
            ),
            const SizedBox(height: 16),

            // Distance slider
            _label('Max Distance — ${_maxDistance.round()} km'),
            SliderTheme(
              data: SliderThemeData(
                activeTrackColor: AppColors.deepBlue,
                inactiveTrackColor: AppColors.surfaceBorder,
                thumbColor: Colors.white,
                overlayColor: AppColors.deepBlue.withValues(alpha: 0.15),
                thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 8, elevation: 4),
              ),
              child: Slider(
                value: _maxDistance,
                label: '${_maxDistance.round()} km',
                semanticFormatterCallback: (v) => 'Maximum distance ${v.round()} kilometres',
                min: 5,
                max: 30,
                divisions: 25,
                onChanged: (v) => setState(() => _maxDistance = v),
              ),
            ),
            const SizedBox(height: 28),

            // Gemini key (optional now, can be added in Settings later)
            _label('Gemini API Key (optional)'),
            const SizedBox(height: 8),
            GeminiKeyField(controller: _keyController),
            const SizedBox(height: 36),

            // CTA
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: double.infinity, minHeight: 52),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: AppGradients.primaryReversed,
                  borderRadius: BorderRadius.circular(26),
                  boxShadow: [
                    BoxShadow(
                        color: AppColors.neonBlue.withValues(alpha: 0.35),
                        blurRadius: 16),
                  ],
                ),
                child: ElevatedButton(
                  onPressed: _saving ? null : _save,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.transparent,
                    shadowColor: Colors.transparent,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(26)),
                  ),
                  child: _saving
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : Text("Let's Go",
                          style: GoogleFonts.outfit(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.w700)),
                ),
              ),
            ),
            const SizedBox(height: 30),
          ]),
        ),
      ),
    );
  }

  Widget _label(String text) => Text(text,
      style: GoogleFonts.outfit(
        color: AppColors.neonBlue,
        fontSize: 13,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.5,
      ));

  Widget _textField() {
    return TextField(
      key: const ValueKey('onboarding-city'),
      controller: _cityController,
      maxLength: maxCityLength,
      textCapitalization: TextCapitalization.words,
      textInputAction: TextInputAction.done,
      style: const TextStyle(color: AppColors.textPrimary, fontSize: 15),
      cursorColor: AppColors.neonBlue,
      decoration: InputDecoration(
        filled: true,
        fillColor: AppColors.surface,
        hintText: 'e.g. Chennai',
        hintStyle: TextStyle(color: AppColors.textSecondary.withValues(alpha: 0.6)),
        errorText: _cityError,
        counterText: '',
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: AppColors.surfaceBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: AppColors.surfaceBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AppColors.neonBlue),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      ),
      onChanged: (_) {
        if (_cityError != null) setState(() => _cityError = null);
      },
    );
  }

  Widget _chipGrid(List<String> options, Set<String> selected) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: options.map((opt) {
        final isSelected = selected.contains(opt);
        return Semantics(
          button: true,
          selected: isSelected,
          child: GestureDetector(
          onTap: () => setState(() {
            isSelected ? selected.remove(opt) : selected.add(opt);
          }),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            constraints: const BoxConstraints(minHeight: 40),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: isSelected
                  ? AppColors.neonBlue.withValues(alpha: 0.1)
                  : AppColors.surfaceBorder,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: isSelected ? AppColors.neonBlue : Colors.transparent,
                width: 1.5,
              ),
            ),
            child: Text(opt,
                style: GoogleFonts.outfit(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: isSelected ? Colors.white : AppColors.textSecondary,
                )),
          ),
          ),
        );
      }).toList(),
    );
  }
}
