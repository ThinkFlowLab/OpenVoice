cmake_minimum_required(VERSION 3.4.1)
project(textinject)

add_library(textinject SHARED napi_init.cpp)
target_compile_features(textinject PRIVATE cxx_std_17)
target_link_libraries(textinject PUBLIC libace_napi.z.so libohinput.so)

add_library(hostruntime SHARED host_runtime.cpp)
target_compile_features(hostruntime PRIVATE cxx_std_17)
target_compile_options(hostruntime PRIVATE -Wall -Wextra -Werror -Wno-unused-command-line-argument)
target_link_libraries(hostruntime PRIVATE libace_napi.z.so libdl.so)
