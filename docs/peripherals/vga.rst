VGA controller
=======================================

The repository contains a VGA controller under ``hw/io/vga/``. It supports
320x240 and 640x480 framebuffers, a line buffer, RGB output, and a small sprite
path. The register bank exposes scanout configuration, frame events and
sprite table access.

Signal interface
-----------------

Port directions are relative to the standalone ``vga`` module. Its register
signals use the local SoC request/response convention.

.. list-table:: VGA module signals
   :header-rows: 1
   :widths: 34 12 18 36

   * - Signal
     - Direction
     - Width
     - Description
   * - ``clk_i``
     - Input
     - 1
     - System clock.
   * - ``rst_n_i``
     - Input
     - 1
     - Active-low reset.
   * - ``interrupt_o``
     - Output
     - 1
     - Frame/event interrupt request.
   * - ``write_i`` / ``read_i``
     - Input
     - 1 each
     - Register or sprite table requests.
   * - ``write_address_i`` / ``read_address_i``
     - Input
     - 7 each
     - Register or sprite table word address.
   * - ``write_data_i[31:0]``
     - Input
     - 32
     - Register or sprite table write data.
   * - ``write_done_o`` / ``read_done_o``
     - Output
     - 1 each
     - Each completion mirrors its request.
   * - ``write_error_o`` / ``read_error_o``
     - Output
     - 1 each
     - Address-range error responses.
   * - ``hsync_o`` / ``vsync_o``
     - Output
     - 1 each
     - Horizontal and vertical VGA synchronization pulses.
   * - ``red_o`` / ``green_o`` / ``blue_o``
     - Output
     - 4 each
     - Four-bit RGB video channels.

Integration status
------------------

The controller in ``hw/io/vga/vga.sv`` drives the top-level VGA pins.
Its MMIO base is ``0x0001_8400`` and its interrupt vector is 9.
VGA control bit 21 selects packed RGB444 from PrismaGPU when written
with scanout disabled. It resets to zero for legacy 16-bit pixel slots.
See ``hw/utils/pkg/vga_pkg.sv`` for the register layout and
:doc:`../architecture/video_system` for the shared framebuffer.
