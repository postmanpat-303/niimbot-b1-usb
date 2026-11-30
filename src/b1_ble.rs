use std::io::{self, BufRead, Write};
use std::{
    collections::{BTreeMap, VecDeque},
    sync::{Arc, Mutex},
    time::Duration,
};
use windows::{
    core::GUID,
    Devices::Bluetooth::{
        Advertisement::{
            BluetoothLEAdvertisementReceivedEventArgs, BluetoothLEAdvertisementWatcher,
            BluetoothLEScanningMode,
        },
        BluetoothAddressType, BluetoothCacheMode, BluetoothConnectionStatus, BluetoothLEDevice,
        GenericAttributeProfile::{
            GattCharacteristic, GattCharacteristicProperties,
            GattClientCharacteristicConfigurationDescriptorValue, GattCommunicationStatus,
            GattDeviceService, GattValueChangedEventArgs, GattWriteOption,
        },
    },
    Foundation::TypedEventHandler,
    Storage::Streams::{DataReader, DataWriter},
    Win32::System::WinRT::{RoInitialize, RoUninitialize, RO_INIT_MULTITHREADED},
};

type Devices = BTreeMap<u64, (String, BluetoothAddressType)>;
type Responses = Arc<Mutex<VecDeque<Vec<u8>>>>;
const SERVICE: GUID = GUID::from_u128(0xe7810a71_73ae_499d_8c15_faa9aef0c3f2);
const CHARACTERISTIC: GUID = GUID::from_u128(0xbef8d6c9_9c21_4c9e_b632_bd58c1009f9f);

#[derive(Default)]
pub struct Bluetooth {
    devices: Arc<Mutex<Devices>>,
    connection: Arc<Mutex<Option<Connection>>>,
}

struct Connection {
    device: BluetoothLEDevice,
    _service: GattDeviceService,
    characteristic: GattCharacteristic,
    token: i64,
    responses: Responses,
}

impl Drop for Connection {
    fn drop(&mut self) {
        let _ = self.characteristic.RemoveValueChanged(self.token);
        let _ = self.device.Close();
    }
}

struct Apartment;
impl Drop for Apartment {
    fn drop(&mut self) {
        unsafe { RoUninitialize() };
    }
}

fn message(error: impl std::fmt::Display) -> String {
    error.to_string()
}

fn worker<T>(operation: impl FnOnce() -> Result<T, String>) -> Result<T, String> {
    operation()
}
fn check(status: GattCommunicationStatus) -> Result<(), String> {
    if status == GattCommunicationStatus::Success {
        Ok(())
    } else {
        Err(format!(
            "The B1 did not respond to Windows Bluetooth (status {}).",
            status.0
        ))
    }
}

fn b1_scan(state: &Bluetooth) -> Result<Vec<(String, String)>, String> {
    let devices = state.devices.clone();
    worker(move || {
        let found = Arc::new(Mutex::new(Devices::new()));
        let captured = found.clone();
        let watcher = BluetoothLEAdvertisementWatcher::new().map_err(message)?;
        watcher
            .SetScanningMode(BluetoothLEScanningMode::Active)
            .map_err(message)?;
        let token = watcher
            .Received(&TypedEventHandler::<
                _,
                BluetoothLEAdvertisementReceivedEventArgs,
            >::new(move |_, event| {
                let Some(event) = event.as_ref() else {
                    return Ok(());
                };
                let name = event.Advertisement()?.LocalName()?.to_string();
                let upper = name.to_ascii_uppercase();
                if (upper == "B1"
                    || upper.starts_with("B1-")
                    || upper == "NIIMBOT B1"
                    || upper.starts_with("NIIMBOT B1-"))
                    && !upper.contains("PRO")
                {
                    if let Ok(mut found) = captured.lock() {
                        found.insert(
                            event.BluetoothAddress()?,
                            (name, event.BluetoothAddressType()?),
                        );
                    }
                }
                Ok(())
            }))
            .map_err(message)?;
        watcher.Start().map_err(message)?;
        std::thread::sleep(Duration::from_secs(4));
        let status = watcher.Status().map_err(message);
        let _ = watcher.Stop();
        let _ = watcher.RemoveReceived(token);
        if status? == windows::Devices::Bluetooth::Advertisement::BluetoothLEAdvertisementWatcherStatus::Aborted {
            return Err("Windows stopped scanning. Check that Bluetooth is on and available.".into());
        }
        let found = found.lock().map_err(message)?;
        *devices.lock().map_err(message)? = found.clone();
        Ok(found
            .iter()
            .map(|(id, (name, _))| (id.to_string(), name.clone()))
            .collect())
    })
}

fn b1_open(state: &Bluetooth, id: String) -> Result<Vec<bool>, String> {
    let address: u64 = id.parse().map_err(message)?;
    let (_, kind) = state
        .devices
        .lock()
        .map_err(message)?
        .get(&address)
        .cloned()
        .ok_or("Missing Bluetooth printer address type.")?;
    let connection = state.connection.clone();
    worker(move || {
        let mut current = connection.lock().map_err(message)?;
        *current = None;
        let device =
            BluetoothLEDevice::FromBluetoothAddressWithBluetoothAddressTypeAsync(address, kind)
                .map_err(message)?
                .join()
                .map_err(message)?;
        let services = device
            .GetGattServicesForUuidWithCacheModeAsync(SERVICE, BluetoothCacheMode::Uncached)
            .map_err(message)?
            .join()
            .map_err(message)?;
        check(services.Status().map_err(message)?)?;
        let service = services
            .Services()
            .map_err(message)?
            .GetAt(0)
            .map_err(|_| "NIIMBOT service not found.")?;
        let chars = service
            .GetCharacteristicsForUuidWithCacheModeAsync(
                CHARACTERISTIC,
                BluetoothCacheMode::Uncached,
            )
            .map_err(message)?
            .join()
            .map_err(message)?;
        check(chars.Status().map_err(message)?)?;
        let characteristic = chars
            .Characteristics()
            .map_err(message)?
            .GetAt(0)
            .map_err(|_| "NIIMBOT print channel not found.")?;
        let properties = characteristic.CharacteristicProperties().map_err(message)?;
        let responses = Responses::default();
        let queue = responses.clone();
        let token = characteristic
            .ValueChanged(&TypedEventHandler::<_, GattValueChangedEventArgs>::new(
                move |_, event| {
                    let Some(event) = event.as_ref() else {
                        return Ok(());
                    };
                    let buffer = event.CharacteristicValue()?;
                    let mut bytes = vec![0; buffer.Length()? as usize];
                    DataReader::FromBuffer(&buffer)?.ReadBytes(&mut bytes)?;
                    if let Ok(mut queue) = queue.lock() {
                        if queue.len() == 256 {
                            queue.pop_front();
                        }
                        queue.push_back(bytes);
                    }
                    Ok(())
                },
            ))
            .map_err(message)?;
        let opened = Connection {
            device,
            _service: service,
            characteristic,
            token,
            responses,
        };
        let mode = if properties.contains(GattCharacteristicProperties::Notify) {
            GattClientCharacteristicConfigurationDescriptorValue::Notify
        } else {
            GattClientCharacteristicConfigurationDescriptorValue::Indicate
        };
        check(
            opened
                .characteristic
                .WriteClientCharacteristicConfigurationDescriptorAsync(mode)
                .map_err(message)?
                .join()
                .map_err(message)?,
        )?;
        *current = Some(opened);
        Ok(vec![
            properties.contains(GattCharacteristicProperties::Write),
            properties.contains(GattCharacteristicProperties::WriteWithoutResponse),
        ])
    })
}

fn b1_write(state: &Bluetooth, bytes: Vec<u8>, acknowledged: bool) -> Result<(), String> {
    if bytes.is_empty() || bytes.len() > 512 {
        return Err("Invalid NIIMBOT packet size.".into());
    }
    let connection = state.connection.clone();
    worker(move || {
        let current = connection.lock().map_err(message)?;
        let opened = current.as_ref().ok_or("Connect the B1 first.")?;
        let writer = DataWriter::new().map_err(message)?;
        writer.WriteBytes(&bytes).map_err(message)?;
        let buffer = writer.DetachBuffer().map_err(message)?;
        let option = if acknowledged {
            GattWriteOption::WriteWithResponse
        } else {
            GattWriteOption::WriteWithoutResponse
        };
        check(
            opened
                .characteristic
                .WriteValueWithOptionAsync(&buffer, option)
                .map_err(message)?
                .join()
                .map_err(message)?,
        )
    })
}

fn b1_read(state: &Bluetooth) -> Result<Vec<Vec<u8>>, String> {
    let connection = state.connection.clone();
    worker(move || {
        let current = connection.lock().map_err(message)?;
        let opened = current.as_ref().ok_or("Connect the B1 first.")?;
        if opened.device.ConnectionStatus().map_err(message)?
            == BluetoothConnectionStatus::Disconnected
        {
            return Err("The B1 disconnected.".into());
        }
        let packets = opened
            .responses
            .lock()
            .map_err(message)?
            .drain(..)
            .collect();
        Ok(packets)
    })
}

fn b1_close(state: &Bluetooth) -> Result<(), String> {
    let connection = state.connection.clone();
    worker(move || {
        *connection.lock().map_err(message)? = None;
        Ok(())
    })
}

fn encode(bytes: &[u8]) -> String {
    bytes.iter().map(|value| format!("{value:02x}")).collect()
}

fn decode(hex: &str) -> Result<Vec<u8>, String> {
    if !hex.is_ascii() || hex.len() % 2 != 0 || hex.len() > 1024 {
        return Err("Invalid frame hex.".into());
    }
    (0..hex.len())
        .step_by(2)
        .map(|index| u8::from_str_radix(&hex[index..index + 2], 16).map_err(message))
        .collect()
}

fn run() -> Result<(), String> {
    unsafe { RoInitialize(RO_INIT_MULTITHREADED) }.map_err(message)?;
    let _apartment = Apartment;
    let state = Bluetooth::default();
    let mut args = std::env::args().skip(1);
    match args.next().as_deref() {
        Some("scan") => {
            for (id, name) in b1_scan(&state)? {
                let devices = state.devices.lock().map_err(message)?;
                let address: u64 = id.parse().map_err(message)?;
                let kind = devices[&address].1 .0;
                println!("{id}/{kind}\t{}", name.replace(['\n', '\r', '\t'], " "));
            }
            return Ok(());
        }
        Some("connect") => {}
        _ => return Err("Expected scan or connect.".into()),
    }
    let id = args.next().ok_or("Missing Bluetooth printer ID.")?;
    let (address, kind) = id.split_once('/').ok_or("Invalid Bluetooth printer ID.")?;
    let address_number = address.parse().map_err(message)?;
    let kind = match kind {
        "0" => BluetoothAddressType::Public,
        "1" => BluetoothAddressType::Random,
        _ => return Err("Unknown Bluetooth address type.".into()),
    };
    state
        .devices
        .lock()
        .map_err(message)?
        .insert(address_number, (String::new(), kind));
    let properties = b1_open(&state, address.to_owned())?;
    if !properties[0] && !properties[1] {
        return Err("The B1 print channel does not support writes.".into());
    }
    println!("OK");
    for line in io::stdin().lock().lines() {
        let line = line.map_err(message)?;
        if let Some(frame) = line.strip_prefix("W ") {
            let frame = decode(frame)?;
            b1_write(&state, frame, !properties[1])?;
            println!("OK");
        } else if line == "R" {
            let packets = b1_read(&state)?;
            println!(
                "{}",
                packets
                    .iter()
                    .map(|bytes| encode(bytes))
                    .collect::<String>()
            );
        } else if line == "Q" {
            return b1_close(&state);
        } else {
            return Err("Unknown Bluetooth helper command.".into());
        }
        io::stdout().flush().map_err(message)?;
    }
    Ok(())
}

fn main() {
    if let Err(error) = run() {
        eprintln!("{error}");
        std::process::exit(1);
    }
}
