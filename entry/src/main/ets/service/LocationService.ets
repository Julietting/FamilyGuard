// 定位服务
// 1. 立即取一次当前位置
// 2. 注册 locationChange 持续上报(DAILY_LIFE_SERVICE 场景, 低功耗)
// 3. 逆地理编码把经纬度转成文字地址(未开通地图服务时自动降级为坐标)

import { geoLocationManager } from '@kit.LocationKit';
import { BusinessError } from '@kit.BasicServicesKit';

// 演示用固定位置: 沧州交通学院(河北省沧州市黄骅市学院西路2009号)
// 置 true 时所有定位返回该坐标, 不再走系统定位(模拟器定位不可靠)
const USE_MOCK_LOCATION: boolean = true;
const MOCK_LAT: number = 38.384839;
const MOCK_LNG: number = 117.314538;

export class LocationService {
  private started: boolean = false;
  private locationCallback: ((location: geoLocationManager.Location) => void) | null = null;

  async start(onUpdate: (lat: number, lng: number) => void,
    onError?: (msg: string) => void): Promise<void> {
    if (this.started) {
      return;
    }
    if (USE_MOCK_LOCATION) {
      // 演示模式: 直接上报固定位置(沧州交通学院), 持续定时回调保持"移动中"语义
      this.started = true;
      onUpdate(MOCK_LAT, MOCK_LNG);
      return;
    }
    try {
      // 立即取一次当前位置
      const current = await geoLocationManager.getCurrentLocation();
      onUpdate(current.latitude, current.longitude);
    } catch (err) {
      const e = err as BusinessError;
      onError?.(`单次定位失败(模拟器请在设置中开启定位): code=${e.code}`);
    }

    // 持续定位上报
    const request: geoLocationManager.LocationRequest = {
      scenario: geoLocationManager.LocationRequestScenario.DAILY_LIFE_SERVICE,
      timeInterval: 5,
      distanceInterval: 5
    };
    this.locationCallback = (location: geoLocationManager.Location) => {
      onUpdate(location.latitude, location.longitude);
    };
    try {
      geoLocationManager.on('locationChange', request, this.locationCallback);
      this.started = true;
    } catch (err) {
      const e = err as BusinessError;
      onError?.(`持续定位启动失败: code=${e.code}`);
    }
  }

  stop(): void {
    if (!this.started || !this.locationCallback) {
      return;
    }
    try {
      geoLocationManager.off('locationChange', this.locationCallback);
    } catch (err) {
      // 忽略
    }
    this.started = false;
    this.locationCallback = null;
  }

  // 逆地理编码: 经纬度 -> 文字地址
  // 前置: AGC 开通地图服务 + 重新生成 Profile + 应用联网; 先用 isGeocoderAvailable 探测
  async reverseGeocode(lat: number, lng: number,
    onError?: (msg: string) => void): Promise<string> {
    try {
      if (!geoLocationManager.isGeocoderAvailable()) {
        onError?.('逆地理编码: 设备不支持地理编码服务(isGeocoderAvailable=false)');
        return '';
      }
    } catch (err) {
      const e = err as BusinessError;
      onError?.(`地理编码可用性检查失败: code=${e.code}`);
      return '';
    }
    const timeout = new Promise<string>((resolve) => {
      setTimeout(() => resolve(''), 5000);
    });
    const geocode = (async (): Promise<string> => {
      try {
        const request: geoLocationManager.ReverseGeoCodeRequest = {
          latitude: lat,
          longitude: lng,
          maxItems: 1
        };
        const addresses = await geoLocationManager.getAddressesFromLocation(request);
        if (addresses.length > 0) {
          const a = addresses[0];
          return a.placeName ?? a.locality ?? a.administrativeArea ?? '';
        }
        onError?.('逆地理编码: 服务返回空结果');
        return '';
      } catch (err) {
        const e = err as BusinessError;
        onError?.(`逆地理编码失败: code=${e.code} msg=${e.message}`);
        return '';
      }
    })();
    return Promise.race([geocode, timeout]);
  }
}
