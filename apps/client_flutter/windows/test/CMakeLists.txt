cmake_minimum_required(VERSION 3.14)
project(securemesh_windows_credential_test LANGUAGES CXX)

add_executable(profile_credential_smoke EXCLUDE_FROM_ALL
  "profile_credential_smoke.cpp"
  "../runner/profile_credential.cpp")
target_compile_features(profile_credential_smoke PRIVATE cxx_std_17)
target_compile_options(profile_credential_smoke PRIVATE /W4 /WX /EHsc)
target_include_directories(profile_credential_smoke PRIVATE "../runner")
target_link_libraries(profile_credential_smoke PRIVATE advapi32 crypt32 ole32)
set_target_properties(profile_credential_smoke PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/credential-tests")
