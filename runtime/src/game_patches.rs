//! Exact-byte compatibility patches for the main executables of imported games.

use crate::{bsd::IPHONE_MODEL, vm::Vm};
use pqcpu::mem::{Memory, PAGE_SIZE};

const RIO_BUNDLE: &str = "com.rovio.angrybirdsrio";

pub(crate) fn apply(identifier: &str, memory: &mut Memory, vm: &mut Vm) {
    if identifier == RIO_BUNDLE && rio_matches(memory) {
        let Ok(address) = vm.allocate(memory, IPHONE_MODEL.len() as u32, 1) else {
            return;
        };
        let [low_first, low_second] = thumb_mov_imm16(0xf240, address as u16);
        let [high_first, high_second] = thumb_mov_imm16(0xf2c0, (address >> 16) as u16);
        // Load the new address into r1, preserving mov r2, sp for the constructor.
        let code: Vec<_> = [
            low_first,
            low_second,
            0x466a,
            high_first,
            high_second,
            0xbf00,
        ]
        .into_iter()
        .flat_map(u16::to_le_bytes)
        .collect();
        if !memory.write_raw(address, IPHONE_MODEL) || !memory.write_raw(RIO_GET_MODEL + 6, &code) {
            let _ = vm.deallocate(memory, address, PAGE_SIZE);
        }
    }
}

/// Angry Birds Rio 2.4.0 for ARMv7 returns "iPod4" from Lua's getModel(), forcing
/// SD textures even on Retina iPhones (#87). Match the complete function and
/// its PC-relative string before redirecting the constructor to hw.machine.
const RIO_GET_MODEL: u32 = 0x495bc;
const RIO_MODEL_LITERAL: u32 = (0x495cc + 4) + 0x61c91b;
const RIO_FUNCTION: [u8; 26] = [
    0x80, 0xb5, 0x6f, 0x46, 0x81, 0xb0, 0x4c, 0xf6, 0x1b, 0x11, 0x6a, 0x46, 0xc0, 0xf2, 0x61, 0x01,
    0x79, 0x44, 0xbe, 0xf1, 0xb4, 0xe2, 0x01, 0xb0, 0x80, 0xbd,
];

fn rio_matches(memory: &Memory) -> bool {
    let mut function = [0; RIO_FUNCTION.len()];
    let mut model = [0; 6];
    memory.read_raw(RIO_GET_MODEL, &mut function)
        && function == RIO_FUNCTION
        && memory.read_raw(RIO_MODEL_LITERAL, &mut model)
        && &model == b"iPod4\0"
}

fn thumb_mov_imm16(opcode: u16, value: u16) -> [u16; 2] {
    [
        opcode | ((value >> 12) & 0xf) | ((value & 0x0800) >> 1),
        0x0100 | ((value & 0x0700) << 4) | (value & 0x00ff),
    ]
}

#[cfg(test)]
mod tests {
    use super::*;
    use pqcpu::{
        cpu::{Cpu, Stop},
        state_reg_write, REG_PC_INTERWORK,
    };

    fn fixture() -> Cpu {
        let mut cpu = Cpu::new();
        assert!(cpu
            .mem
            .map(RIO_GET_MODEL & !(PAGE_SIZE - 1), PAGE_SIZE.into(), 5));
        assert!(cpu
            .mem
            .map(RIO_MODEL_LITERAL & !(PAGE_SIZE - 1), PAGE_SIZE.into(), 1));
        assert!(cpu.mem.write_raw(RIO_GET_MODEL, &RIO_FUNCTION));
        assert!(cpu.mem.write_raw(RIO_MODEL_LITERAL, b"iPod4\0"));
        cpu
    }

    #[test]
    fn rio_patch_passes_the_guest_model_to_the_constructor() {
        let mut cpu = fixture();
        assert!(rio_matches(&cpu.mem));
        apply(RIO_BUNDLE, &mut cpu.mem, &mut Vm::default());
        state_reg_write(
            &mut cpu.st,
            REG_PC_INTERWORK,
            u64::from((RIO_GET_MODEL + 6) | 1),
        );
        assert!(matches!(cpu.run(20, 0x495ce), Stop::Until));
        let mut model = [0; IPHONE_MODEL.len()];
        assert!(cpu.mem.read_raw(cpu.st.r[1], &mut model));
        assert_eq!(model, IPHONE_MODEL);
        let mut original = [0; 6];
        assert!(cpu.mem.read_raw(RIO_MODEL_LITERAL, &mut original));
        assert_eq!(&original, b"iPod4\0");
    }

    #[test]
    fn rio_patch_requires_the_bundle_instructions_and_literal() {
        for (identifier, change) in [
            ("com.example.OtherGame", None),
            (RIO_BUNDLE, Some(RIO_GET_MODEL)),
            (RIO_BUNDLE, Some(RIO_MODEL_LITERAL)),
        ] {
            let mut cpu = fixture();
            if let Some(address) = change {
                assert!(cpu.mem.write_raw(address, &[0]));
            }
            let mut before = [0; RIO_FUNCTION.len()];
            assert!(cpu.mem.read_raw(RIO_GET_MODEL, &mut before));
            apply(identifier, &mut cpu.mem, &mut Vm::default());
            let mut after = [0; RIO_FUNCTION.len()];
            assert!(cpu.mem.read_raw(RIO_GET_MODEL, &mut after));
            assert_eq!(before, after);
        }
    }
}
