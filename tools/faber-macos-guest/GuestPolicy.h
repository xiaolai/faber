#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
uint8_t faber_guest_identity_v1(bool,bool,bool,bool,bool,bool);
uint8_t faber_guest_launch_v1(bool,bool,bool,bool,bool,bool);
bool faber_guest_argv_v1(size_t,bool,bool,size_t);
uint8_t faber_guest_pid_v1(size_t,bool,bool);
