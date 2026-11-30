require "json"

package = JSON.parse(File.read(File.join(__dir__, "package.json")))

Pod::Spec.new do |s|
  s.name         = "attentive-react-native-sdk"
  s.version      = package["version"]
  s.summary      = package["description"]
  s.homepage     = package["homepage"]
  s.license      = package["license"]
  s.authors      = package["author"]

  s.platforms    = { :ios => "15.0" }
  s.source       = { :git => "https://github.com/attentive-mobile/attentive-react-native-sdk.git", :tag => "#{s.version}" }

  s.source_files = "ios/**/*.{h,m,mm,swift}"
  # Checkouts that predate the removed dev Xcode project can still hold its codegen output in ios/build,
  # generated against the devDependency React Native. Compiled into the pod, its headers (e.g.
  # FBReactNativeSpecJSI.h) shadow the host's own. Only local path installs hit this; npm omits ios/build.
  s.exclude_files = "ios/build/**/*"
  s.public_header_files = "ios/AttentiveReactNativeSdk.h"

  s.dependency 'ATTNSDKFramework', '2.2.1'
  s.swift_versions = ['5']

  install_modules_dependencies(s)
end
