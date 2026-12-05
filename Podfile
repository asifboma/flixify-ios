platform :ios, '16.0'
project 'Flixify.xcodeproj'

target 'Flixify' do
  use_frameworks!
  # VLC for iOS's playback engine: every codec and container (MKV, HEVC, AV1, DTS, PGS subtitles…)
  pod 'MobileVLCKit', '~> 3.6.0'
end

post_install do |installer|
  installer.pods_project.targets.each do |t|
    t.build_configurations.each do |c|
      c.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '16.0'
      c.build_settings['CODE_SIGNING_ALLOWED'] = 'NO'
    end
  end
end
