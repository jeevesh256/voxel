import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../widgets/squishy_action_button.dart';
import '../widgets/voxel_toast.dart';

class UserProfilePrefs {
  static const String nameKey = 'user_profile_name';
  static const String avatarPathKey = 'user_profile_avatar_path';
  static const String iconIndexKey = 'user_profile_icon_index';
  static const String vibeKey = 'user_profile_vibe';
  static final ValueNotifier<int> profileVersion = ValueNotifier<int>(0);

  static const List<IconData> avatarIcons = [
    Icons.person_rounded,
    Icons.headphones_rounded,
    Icons.music_note_rounded,
    Icons.graphic_eq_rounded,
    Icons.auto_awesome_rounded,
    Icons.bolt_rounded,
  ];

  static const List<String> vibes = [
    'Audiophile',
    'Night Owl',
    'Crate Digger',
    'Radio Head',
    'Bass Chaser',
    'Chill Mode',
  ];

  static IconData vibeIcon(String vibe) {
    switch (vibe) {
      case 'Audiophile':
        return Icons.headphones_rounded;
      case 'Night Owl':
        return Icons.nights_stay_rounded;
      case 'Crate Digger':
        return Icons.album_rounded;
      case 'Radio Head':
        return Icons.radio_rounded;
      case 'Bass Chaser':
        return Icons.graphic_eq_rounded;
      case 'Chill Mode':
        return Icons.spa_rounded;
      default:
        return Icons.tag_rounded;
    }
  }
}

class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key});

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _customTagController = TextEditingController();
  final ImagePicker _picker = ImagePicker();

  String? _avatarPath;
  int _selectedIconIndex = 0;
  String _selectedVibe = '';
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _nameController.addListener(() {
      if (mounted) setState(() {});
    });
    _loadProfile();
  }

  Future<void> _loadProfile() async {
    final prefs = await SharedPreferences.getInstance();
    final savedName = prefs.getString(UserProfilePrefs.nameKey) ?? '';
    final savedAvatar = prefs.getString(UserProfilePrefs.avatarPathKey);
    final savedIcon = prefs.getInt(UserProfilePrefs.iconIndexKey) ?? 0;
    final savedVibe = prefs.getString(UserProfilePrefs.vibeKey) ?? '';
    if (!mounted) return;
    setState(() {
      _nameController.text = savedName;
      _avatarPath = savedAvatar;
      _selectedIconIndex =
          savedIcon.clamp(0, UserProfilePrefs.avatarIcons.length - 1);
      _selectedVibe = savedVibe;
    });
  }

  Future<void> _pickAvatar() async {
    try {
      final picked = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 512,
        maxHeight: 512,
        imageQuality: 85,
      );
      if (picked == null) return;
      final dir = await getApplicationDocumentsDirectory();
      final dest = File('${dir.path}/user_avatar.jpg');
      await File(picked.path).copy(dest.path);
      PaintingBinding.instance.imageCache.evict(FileImage(dest));
      if (mounted) {
        setState(() => _avatarPath = dest.path);
      }
    } catch (_) {
      if (mounted) VoxelToast.show(context, 'Could not pick image');
    }
  }

  Future<void> _removeAvatar() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(UserProfilePrefs.avatarPathKey);
    if (_avatarPath != null) {
      try {
        final f = File(_avatarPath!);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    if (mounted) {
      setState(() => _avatarPath = null);
    }
    UserProfilePrefs.profileVersion.value++;
  }

  Future<void> _resetProfile() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(UserProfilePrefs.nameKey);
    await prefs.remove(UserProfilePrefs.iconIndexKey);
    await prefs.remove(UserProfilePrefs.vibeKey);
    await _removeAvatar();
    if (!mounted) return;
    setState(() {
      _nameController.clear();
      _selectedIconIndex = 0;
      _selectedVibe = '';
    });
    UserProfilePrefs.profileVersion.value++;
    VoxelToast.show(context, 'Profile reset');
  }

  Future<void> _saveProfile() async {
    if (_saving) return;
    setState(() => _saving = true);
    final prefs = await SharedPreferences.getInstance();
    final trimmed = _nameController.text.trim();
    if (trimmed.isEmpty) {
      await prefs.remove(UserProfilePrefs.nameKey);
    } else {
      await prefs.setString(UserProfilePrefs.nameKey, trimmed);
    }
    await prefs.setInt(UserProfilePrefs.iconIndexKey, _selectedIconIndex);
    if (_selectedVibe.isEmpty) {
      await prefs.remove(UserProfilePrefs.vibeKey);
    } else {
      await prefs.setString(UserProfilePrefs.vibeKey, _selectedVibe);
    }
    if (_avatarPath != null && _avatarPath!.isNotEmpty) {
      await prefs.setString(UserProfilePrefs.avatarPathKey, _avatarPath!);
    } else {
      await prefs.remove(UserProfilePrefs.avatarPathKey);
    }
    if (!mounted) return;
    setState(() => _saving = false);
    UserProfilePrefs.profileVersion.value++;
    VoxelToast.show(context, 'Profile saved');
    Navigator.of(context).pop(true);
  }

  Future<void> _showCustomTagDialog() async {
    final isPreset = UserProfilePrefs.vibes.contains(_selectedVibe);
    _customTagController.text = isPreset ? '' : _selectedVibe;
    final custom = await showDialog<String>(
      context: context,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        return AlertDialog(
          backgroundColor: scheme.surfaceContainerHigh,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          title: const Text(
            'Custom Tag',
            style: TextStyle(fontWeight: FontWeight.w800),
          ),
          content: TextField(
            controller: _customTagController,
            autofocus: true,
            maxLength: 20,
            textCapitalization: TextCapitalization.words,
            decoration: InputDecoration(
              hintText: 'e.g. Late Night Mix',
              filled: true,
              fillColor: scheme.surfaceContainer,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide.none,
              ),
            ),
            onSubmitted: (val) => Navigator.of(ctx).pop(val.trim()),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(ctx).pop(_customTagController.text.trim()),
              child: const Text('Apply'),
            ),
          ],
        );
      },
    );
    if (custom != null && mounted) {
      setState(() {
        _selectedVibe = custom;
      });
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _customTagController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasCustomPhoto = _avatarPath != null &&
        _avatarPath!.isNotEmpty &&
        File(_avatarPath!).existsSync();
    final previewName = _nameController.text.trim().isNotEmpty
        ? _nameController.text.trim()
        : 'Voxel';

    return Scaffold(
      backgroundColor: scheme.surface,
      appBar: AppBar(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: const Text(
          'Profile',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          20,
          12,
          20,
          MediaQuery.of(context).padding.bottom + 28,
        ),
        children: [
          // Centered Hero Header
          Column(
            children: [
              GestureDetector(
                onTap: _pickAvatar,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      width: 116,
                      height: 116,
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        shape: BoxShape.circle,
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: hasCustomPhoto
                          ? Image.file(
                              File(_avatarPath!),
                              cacheWidth: 300,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => Icon(
                                UserProfilePrefs
                                    .avatarIcons[_selectedIconIndex],
                                size: 52,
                                color: scheme.onPrimaryContainer,
                              ),
                            )
                          : Icon(
                              UserProfilePrefs
                                  .avatarIcons[_selectedIconIndex],
                              size: 52,
                              color: scheme.onPrimaryContainer,
                            ),
                    ),
                    Positioned(
                      right: 2,
                      bottom: 2,
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: scheme.primary,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: scheme.surface,
                            width: 2.5,
                          ),
                        ),
                        child: Icon(
                          Icons.photo_camera_rounded,
                          size: 16,
                          color: scheme.onPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Text(
                previewName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: scheme.onSurface,
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.4,
                ),
              ),
              if (_selectedVibe.isNotEmpty) ...[
                const SizedBox(height: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                  decoration: BoxDecoration(
                    color: scheme.tertiaryContainer,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        UserProfilePrefs.vibeIcon(_selectedVibe),
                        size: 14,
                        color: scheme.onTertiaryContainer,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _selectedVibe,
                        style: TextStyle(
                          color: scheme.onTertiaryContainer,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (hasCustomPhoto) ...[
                const SizedBox(height: 8),
                TextButton.icon(
                  onPressed: _removeAvatar,
                  style: TextButton.styleFrom(
                    foregroundColor: scheme.onSurfaceVariant,
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.close_rounded, size: 16),
                  label: const Text(
                    'Remove photo',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 24),

          // Display Name
          Text(
            'Display Name',
            style: TextStyle(
              color: scheme.onSurfaceVariant,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _nameController,
            textCapitalization: TextCapitalization.words,
            maxLength: 24,
            style: TextStyle(
              color: scheme.onSurface,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
            decoration: InputDecoration(
              hintText: 'Voxel',
              counterText: '',
              filled: true,
              fillColor: scheme.surfaceContainerHigh,
              prefixIcon: Icon(
                Icons.badge_rounded,
                color: scheme.onSurfaceVariant,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(18),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 22),

          // Avatar Icon
          Text(
            'Avatar Icon',
            style: TextStyle(
              color: scheme.onSurfaceVariant,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: List.generate(
              UserProfilePrefs.avatarIcons.length,
              (index) {
                final selected =
                    !hasCustomPhoto && index == _selectedIconIndex;
                return GestureDetector(
                  onTap: () {
                    setState(() {
                      _selectedIconIndex = index;
                      _avatarPath = null;
                    });
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: selected
                          ? scheme.primaryContainer
                          : scheme.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(selected ? 15 : 24),
                    ),
                    child: Icon(
                      UserProfilePrefs.avatarIcons[index],
                      color: selected
                          ? scheme.onPrimaryContainer
                          : scheme.onSurfaceVariant,
                      size: 22,
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 22),

          // Profile Tag
          Text(
            'Profile Tag',
            style: TextStyle(
              color: scheme.onSurfaceVariant,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ...UserProfilePrefs.vibes.map((vibe) {
                final selected = _selectedVibe == vibe;
                return Material(
                  color: selected
                      ? scheme.tertiaryContainer
                      : scheme.surfaceContainerHigh,
                  shape: const StadiumBorder(),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () {
                      setState(() {
                        _selectedVibe = selected ? '' : vibe;
                      });
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            UserProfilePrefs.vibeIcon(vibe),
                            size: 16,
                            color: selected
                                ? scheme.onTertiaryContainer
                                : scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 7),
                          Text(
                            vibe,
                            style: TextStyle(
                              color: selected
                                  ? scheme.onTertiaryContainer
                                  : scheme.onSurface,
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
              if (_selectedVibe.isNotEmpty &&
                  !UserProfilePrefs.vibes.contains(_selectedVibe))
                Material(
                  color: scheme.tertiaryContainer,
                  shape: const StadiumBorder(),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => setState(() => _selectedVibe = ''),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.tag_rounded,
                            size: 16,
                            color: scheme.onTertiaryContainer,
                          ),
                          const SizedBox(width: 7),
                          Text(
                            _selectedVibe,
                            style: TextStyle(
                              color: scheme.onTertiaryContainer,
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.close_rounded,
                            size: 14,
                            color: scheme.onTertiaryContainer,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              Material(
                color: scheme.surfaceContainerHigh,
                shape: const StadiumBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: _showCustomTagDialog,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.add_rounded,
                          size: 16,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          'Custom',
                          style: TextStyle(
                            color: scheme.primary,
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 28),

          // Squishy Reset / Save Row
          ExpressiveButtonRow(
            height: 52,
            leftFlex: 1.0,
            rightFlex: 1.8,
            left: SquishyButtonParams(
              icon: const Icon(Icons.refresh_rounded, size: 19),
              label: const Text('Reset'),
              backgroundColor: scheme.surfaceContainerHigh,
              foregroundColor: scheme.onSurfaceVariant,
              onTap: _resetProfile,
            ),
            right: SquishyButtonParams(
              icon: const Icon(Icons.check_rounded, size: 20),
              label: Text(_saving ? 'Saving...' : 'Save Profile'),
              backgroundColor: scheme.primary,
              foregroundColor: scheme.onPrimary,
              onTap: _saveProfile,
            ),
          ),
        ],
      ),
    );
  }
}
