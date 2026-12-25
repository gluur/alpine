// SPDX-License-Identifier: GPL-3.0-only
// Drives the display and state code in a fixed order, without threads, so that
// the I2C traffic of two builds can be compared byte for byte.
#include "config.h"

kvm_sys_state_t kvm_sys_state;
kvm_oled_state_t kvm_oled_state;

static void show(int page, int sub_page)
{
	bool first = kvm_oled_state.page != page;
	bool changed = kvm_oled_state.sub_page != sub_page;
	kvm_sys_state.page = kvm_oled_state.page = page;
	kvm_sys_state.sub_page = kvm_oled_state.sub_page = sub_page;
	if (page == 0)
		kvm_main_ui_disp(first, changed);
	else
		kvm_wifi_config_ui_disp(first, changed);
}

int main()
{
	OLED_state = oled_exist();
	printf("oled=%d hw=%d\n", OLED_state, kvm_hw_ver);
	if (!OLED_state)
		return 0;

	OLED_Init();
	OLED_ColorTurn(0);
	OLED_DisplayTurn(0);
	OLED_Clear();
	kvm_show_UE();
	OLED_Clear();

	// The states come from files, as on the device.
	kvm_update_usb_state();
	kvm_update_stream_fps();
	kvm_update_hdmi_res();
	kvm_update_stream_type();
	kvm_update_stream_qlty();
	kvm_update_hdmi_state();
	kvm_update_hdmi_state();
	get_ping_allow_state();
	int fed = check_watchdog();
	int not_fed = check_watchdog();
	printf("usb=%d fps=%d res=%dx%d type=%d qlty=%d hdmi=%d ping=%d wd=%d,%d,%d\n",
		kvm_sys_state.usb_state, kvm_sys_state.now_fps, kvm_sys_state.hdmi_width,
		kvm_sys_state.hdmi_height, kvm_sys_state.type, kvm_sys_state.qlty,
		kvm_sys_state.hdmi_state, kvm_sys_state.ping_allow, watchdog_sf_is_open(),
		fed, not_fed);

	strcpy((char *)kvm_sys_state.eth_addr, "192.168.222.197");
	strcpy((char *)kvm_sys_state.wifi_addr, "10.1.2.3");
	for (int eth = -1; eth <= 3; eth++)
		for (int wifi = -2; wifi <= 1; wifi++) {
			kvm_sys_state.eth_state = eth;
			kvm_sys_state.wifi_state = wifi;
			for (int i = 0; i < 7; i++) // both addresses take their turn
				show(0, 0);
		}
	for (int i = 0; i <= 4; i++) {
		kvm_sys_state.usb_state = kvm_sys_state.hdmi_state = i % 3 - 1;
		kvm_sys_state.type = i % 3;
		kvm_sys_state.qlty = i;
		kvm_sys_state.now_fps = i * 30;
		kvm_sys_state.hdmi_width = i * 480;
		kvm_sys_state.hdmi_height = i * 270;
		show(0, 0);
	}
	show(0, 1);
	show(0, 0);

	strcpy(kvm_sys_state.wifi_ap_pass, "11223344");
	for (int i = 0; i <= 5; i++)
		show(1, i);
	show(0, 0);
	return 0;
}
