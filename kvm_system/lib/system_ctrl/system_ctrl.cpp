#include "system_ctrl.h"

using namespace maix;
using namespace maix::sys;

extern kvm_sys_state_t kvm_sys_state;
extern kvm_oled_state_t kvm_oled_state;

uint8_t sta_connect_ap(void)
{
	uint8_t RW_Data[10] = {0};
	FILE *fp;
	fp = popen("hostapd_cli all sta | grep aid", "r");
	if(fp == NULL) return 0;
	fgets((char*)RW_Data, 2, fp);
	pclose(fp);
	if(RW_Data[0] == 'a') return 1;
	else return 0;
}

uint8_t ssid_pass_ok(void)
{
	if(access("/kvmapp/kvm/wifi_try_connect", F_OK) == 0) return 1;
	else return 0;
}

uint8_t wifi_connected(void)
{
	uint8_t RW_Data[20] = {0};
	FILE *fp;
	fp = popen("wpa_cli -i wlan0 status | grep \"wpa_state\"", "r");
	if(fp == NULL) return 0;
	fgets((char*)RW_Data, 15, fp);
	pclose(fp);
	if(RW_Data[10] == 'S') return 0;
	else if(RW_Data[10] == 'C') return 1;
	else return 0;
}

void kvm_start_wifi_config_process(void)
{
	if(kvm_sys_state.wifi_config_process == -1){
		// printf("[kvmw]开始配置wifi\n");
		kvm_sys_state.wifi_config_process = 0;
		kvm_sys_state.sub_page = 0;
	}
}

void kvm_wifi_web_config_process()
{
	if(ssid_pass_ok()){
		system("rm /kvmapp/kvm/wifi_try_connect");
		system("/etc/init.d/S30wifi restart");
		kvm_sys_state.wifi_config_process = 3;
		// 尝试连接wifi
		if(kvm_sys_state.wifi_config_process == 3){
			// time::sleep_ms(WIFI_CONNECTION_DELAY);
			if(wifi_connected()){
				// 连上了
				kvm_sys_state.wifi_config_process = -1;
			} else {
				// 没连上
				kvm_sys_state.wifi_config_process = 0;
			}
		}
	}
}

void kvm_wifi_config_process()
{	
	int temp;
	char ran_num;
	static char cmd[70];
	switch(kvm_sys_state.wifi_config_process){
		case -1:
			// printf("[kvms]Not in the process of configuring WiFi\n");
			break;
		case 0: // 启动wifi
			srand((unsigned)time::time_ms());
			for(temp = 0; temp < 4; temp++){
				do{
					ran_num = (char)rand()%10 + '0';
					if(temp == 0) break;
				} while (ran_num == kvm_sys_state.wifi_ap_pass[(temp-1)*2]);
				kvm_sys_state.wifi_ap_pass[temp*2] = ran_num;
				kvm_sys_state.wifi_ap_pass[temp*2+1] = ran_num;
			}
			kvm_sys_state.wifi_ap_pass[8] = '\0';

			sprintf(cmd, "echo %s > /kvmapp/kvm/ap.pass", kvm_sys_state.wifi_ap_pass);
			system("echo Gluur > /kvmapp/kvm/ap.ssid");
			system(cmd);
			system("/etc/init.d/S30wifi ap");

			kvm_sys_state.wifi_config_process = 1;
			kvm_sys_state.sub_page = 1;
			break;
		case 1: // 等待设备连接
			if(sta_connect_ap()){
				kvm_sys_state.wifi_config_process = 2;
				kvm_sys_state.sub_page = 3;
			}
			break;
		case 2: // 等待输入帐号密码
			if(ssid_pass_ok()){
				system("rm /kvmapp/kvm/wifi_try_connect");
				system("/etc/init.d/S30wifi restart");
				kvm_sys_state.wifi_config_process = 3;
				kvm_sys_state.sub_page = 5;
			}
			break;
		case 3: // 尝试连接wifi
			time::sleep_ms(WIFI_CONNECTION_DELAY);
			if(wifi_connected()){
				// 连上了
				kvm_sys_state.wifi_config_process = -1;
				kvm_sys_state.page = 0;
				kvm_sys_state.sub_page = 0;
			} else {
				// 没连上
				kvm_sys_state.wifi_config_process = 0;
				kvm_sys_state.sub_page = 0;
			}
			break;
	}
}

uint8_t kvm_reset_password(void)
{
	// Upstream also sets the root password to "root" here. This build never
	// sets a known password: the web login goes back to its first-use state,
	// and the root password can be set again from there.
	return system("rm -f /etc/kvm/pwd; sync") == 0 ? 0 : 1;
}
