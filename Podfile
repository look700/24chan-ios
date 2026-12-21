platform :ios, '16.0'
project 'Reader2ch.xcodeproj'
use_frameworks!

target 'Reader2ch' do
  pod 'MobileVLCKit', '~> 3.3'
end

post_install do |installer|
  installer.pods_project.targets.each do |target|
    target.build_configurations.each do |config|
      config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '16.0'
      config.build_settings['ENABLE_USER_SCRIPT_SANDBOXING'] = 'NO'
    end
  end
end
