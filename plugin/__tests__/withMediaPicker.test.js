// Expo is an optional peer, so it is not installed here. withInfoPlist only has
// to hand the plugin the Info.plist it would write.
jest.mock(
  'expo/config-plugins',
  () => ({ withInfoPlist: (config, action) => action({ ...config, modResults: config.ios }) }),
  { virtual: true }
);

const withMediaPicker = require('../../app.plugin');

const infoPlist = (props, existing = {}) =>
  withMediaPicker({ ios: { ...existing } }, props).modResults;

it('fills in all three usage descriptions', () => {
  expect(infoPlist(undefined)).toEqual({
    NSCameraUsageDescription: expect.stringContaining('camera'),
    NSMicrophoneUsageDescription: expect.stringContaining('microphone'),
    NSPhotoLibraryUsageDescription: expect.stringContaining('photos'),
  });
});

it('prefers the plugin option, then what the app already has', () => {
  const existing = { NSCameraUsageDescription: 'app', NSMicrophoneUsageDescription: 'app' };

  expect(infoPlist({ cameraPermission: 'option' }, existing)).toMatchObject({
    NSCameraUsageDescription: 'option',
    NSMicrophoneUsageDescription: 'app',
  });
});

it('removes a key set to false, even one the app already has', () => {
  const plist = infoPlist(
    { microphonePermission: false },
    { NSMicrophoneUsageDescription: 'app', CFBundleName: 'Demo' }
  );

  expect(plist).not.toHaveProperty('NSMicrophoneUsageDescription');
  expect(plist).toHaveProperty('CFBundleName', 'Demo');
});
